defmodule SlipdockCLI.CaptureTest do
  @moduledoc """
  `slipdock capture` (#4376): a hook's one line. The transcript is read from
  `--file` (or stdin, `--file -`) and sent whole, with the flags mapped onto
  `capture_conversation`'s params; the server trims it. Switches are parsed
  from argv as a hook types them, so the request shows what reached it.
  """
  # Sync: sets HOME and the SLIPDOCK_* variables, which are one environment
  # for the whole VM.
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias SlipdockCLI.{FakeServer, Wiki}

  setup do
    home = Path.join(System.tmp_dir!(), "slipdock-capture-#{System.unique_integer([:positive])}")
    File.mkdir_p!(home)
    saved = Map.new(~w(HOME SLIPDOCK_URL SLIPDOCK_TOKEN KANBAN_TOKEN), &{&1, System.get_env(&1)})
    System.put_env("HOME", home)
    System.put_env("SLIPDOCK_TOKEN", "test-token")
    Enum.each(~w(SLIPDOCK_URL KANBAN_TOKEN), &System.delete_env/1)

    on_exit(fn ->
      Enum.each(saved, fn
        {k, nil} -> System.delete_env(k)
        {k, v} -> System.put_env(k, v)
      end)

      File.rm_rf!(home)
    end)

    %{home: home}
  end

  @answer ~s({"capture":{"status":"created","code":"W-9","title":"2026-12-03 14.10 code demo 5f0c2a7e","chars":120,"cut":0,"job":41}})

  defp capture(argv, input \\ "") do
    {opts, args, []} = OptionParser.parse(argv, strict: SlipdockCLI.switches())
    System.put_env("SLIPDOCK_URL", FakeServer.start([{201, @answer}]))
    out = capture_io([input: input], fn -> Wiki.run("capture", args, opts) end)
    assert_received {:request, "POST", "/api/conversations", body}
    {JSON.decode!(body), out}
  end

  test "--file sends the file's text whole, with every flag as its param", %{home: home} do
    path = Path.join(home, "session.jsonl")
    File.write!(path, ~s({"type":"user","message":{"content":"hi"}}\n))

    {body, out} =
      capture([
        "--file",
        path,
        "--source",
        "code",
        "--session",
        "5f0c2a7e",
        "--project",
        "demo",
        "--started",
        "2026-12-03T14:10:00Z",
        "--ended",
        "2026-12-03T15:00:00Z"
      ])

    assert body == %{
             "transcript" => ~s({"type":"user","message":{"content":"hi"}}\n),
             "source" => "code",
             "session_id" => "5f0c2a7e",
             "project" => "demo",
             "started" => "2026-12-03T14:10:00Z",
             "ended" => "2026-12-03T15:00:00Z"
           }

    assert out =~ "created W-9  2026-12-03 14.10 code demo 5f0c2a7e"
    # Its extraction job (#4379).
    assert out =~ "extraction: job #41 in the memory pool"
  end

  test "--file - reads the transcript from stdin" do
    {body, _out} =
      capture(~w(--file - --source chat --session c-1), "Human: hello\nAssistant: hi\n")

    assert body["transcript"] == "Human: hello\nAssistant: hi\n"
    assert body["source"] == "chat"
    assert body["session_id"] == "c-1"
  end

  test "takes only its own flags" do
    assert SlipdockCLI.Op.takes("capture") == ~w(ended file project session source started)

    assert {:error, message} = SlipdockCLI.Op.check("capture", body: "x")
    assert message =~ "slipdock capture does not take --body"
  end

  test "an unchanged capture says no extraction job" do
    unchanged =
      ~s({"capture":{"status":"unchanged","code":"W-9","title":"t","chars":5,"cut":0,"job":null}})

    System.put_env("SLIPDOCK_URL", FakeServer.start([{200, unchanged}]))

    {opts, args, []} =
      OptionParser.parse(~w(--file - --source chat --session c-1), strict: SlipdockCLI.switches())

    out = capture_io([input: "hello"], fn -> Wiki.run("capture", args, opts) end)

    assert out =~ "unchanged W-9"
    refute out =~ "extraction"
  end
end

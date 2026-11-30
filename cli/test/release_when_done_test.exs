defmodule SlipdockCLI.ReleaseWhenDoneTest do
  @moduledoc """
  Release when done (#4182) at the CLI: `add`/`edit --release-when-done`
  send `release_when_done: true`, `--no-release-when-done` sends false,
  neither sends nothing, and `card` shows a marked card's On merge line.
  """
  # Sync: sets HOME and the SLIPDOCK_* variables, which are one environment
  # for the whole VM.
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias SlipdockCLI.{Boards, FakeServer, Render}

  setup do
    home = Path.join(System.tmp_dir!(), "slipdock-rwd-#{System.unique_integer([:positive])}")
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
  end

  @card ~s({"card":{"id":7,"title":"Ship","column":"To Do","priority":"none","flags":[],"tags":[],"comments":[],"checklist":{"done":0,"total":0}}})

  defp run(command, args, argv, status) do
    {opts, _args, []} = OptionParser.parse(argv, strict: SlipdockCLI.switches())
    System.put_env("SLIPDOCK_URL", FakeServer.start([{status, @card}]))
    capture_io(fn -> Boards.run(command, args, opts) end)
  end

  test "add --release-when-done sends it in the one create" do
    run("add", ["b", "Ship"], ["--release-when-done"], 201)
    assert_received {:request, "POST", "/api/boards/b/cards", body}
    assert %{"release_when_done" => true} = JSON.decode!(body)
  end

  test "add without it sends nothing" do
    run("add", ["b", "Ship"], [], 201)
    assert_received {:request, "POST", "/api/boards/b/cards", body}
    refute Map.has_key?(JSON.decode!(body), "release_when_done")
  end

  test "edit marks it, and --no-release-when-done clears it" do
    run("edit", ["7"], ["--release-when-done"], 200)
    assert_received {:request, "PATCH", "/api/cards/7", body}
    assert JSON.decode!(body) == %{"release_when_done" => true}

    run("edit", ["7"], ["--no-release-when-done"], 200)
    assert_received {:request, "PATCH", "/api/cards/7", body}
    assert JSON.decode!(body) == %{"release_when_done" => false}
  end

  defp card(extra) do
    Map.merge(
      %{
        "id" => 7,
        "title" => "Ship",
        "board_id" => 3,
        "blocked_by" => [],
        "blocks" => [],
        "flags" => [],
        "tags" => [],
        "assignees" => [],
        "checklist" => %{"done" => 0, "total" => 0, "items" => []},
        "comments" => [],
        "attachments" => [],
        "urls" => [],
        "links" => []
      },
      extra
    )
  end

  test "card shows a marked card's On merge line, and none otherwise" do
    out = capture_io(fn -> Render.card(card(%{"release_when_done" => true})) end)
    assert out =~ ~r/On merge:\s+asks for a release \(Release when done\)/

    refute capture_io(fn -> Render.card(card(%{})) end) =~ "On merge:"
  end

  test "--help lists it under add and edit" do
    help = capture_io(fn -> SlipdockCLI.main(["--help"]) end)
    [_, add] = String.split(help, "\n  add <board> <title>", parts: 2)
    [add, edit] = String.split(add, "\n  edit <id>", parts: 2)
    assert add =~ "--release-when-done"
    assert edit =~ "--release-when-done | --no-release-when-done"
  end
end

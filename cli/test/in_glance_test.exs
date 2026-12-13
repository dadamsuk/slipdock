defmodule SlipdockCLI.InGlanceTest do
  @moduledoc """
  `set-board --no-in-glance` / `--in-glance` (#4754): parses, and sends
  `in_glance` to the board, so the CLI switches a board off the At a glance
  page as the web settings and REST do.
  """
  # Sync: sets HOME and the SLIPDOCK_* variables, which are one environment
  # for the whole VM.
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias SlipdockCLI.{Boards, FakeServer}

  setup do
    home = Path.join(System.tmp_dir!(), "slipdock-glance-#{System.unique_integer([:positive])}")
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

  defp serve(body), do: System.put_env("SLIPDOCK_URL", FakeServer.start([{200, body}]))

  for {flag, value} <- [{"--no-in-glance", false}, {"--in-glance", true}] do
    test "#{flag} parses and is sent to the board" do
      {opts, ["set-board", "demo"], []} =
        OptionParser.parse(["set-board", "demo", unquote(flag)], strict: SlipdockCLI.switches())

      assert opts[:in_glance] == unquote(value)

      serve(~s({"board":{"id":3,"name":"Demo"}}))
      capture_io(fn -> Boards.run("set-board", ["demo"], opts) end)
      assert_received {:request, "PATCH", "/api/boards/demo", sent}
      assert JSON.decode!(sent) == %{"in_glance" => unquote(value)}
    end
  end
end

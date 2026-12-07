defmodule SlipdockCLI.QuickActionsTest do
  @moduledoc """
  `slipdock quick-actions`, `new-quick-action`, `set-quick-action`,
  `delete-quick-action` and `run-quick-action` (#4527): what they send and
  print. The server's side is in
  `test/slipdock_web/controllers/api/quick_actions_test.exs`.
  """
  # Sync: sets HOME and the SLIPDOCK_* variables, one environment per VM.
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias SlipdockCLI.{FakeServer, QuickActions}

  @vars ~w(HOME CLAUDECODE SLIPDOCK_JOB_ID SLIPDOCK_URL SLIPDOCK_TOKEN KANBAN_TOKEN)

  setup do
    home = Path.join(System.tmp_dir!(), "slipdock-quick-#{System.unique_integer([:positive])}")
    File.mkdir_p!(home)
    saved = Map.new(@vars, &{&1, System.get_env(&1)})
    Enum.each(@vars, &System.delete_env/1)
    System.put_env("HOME", home)
    System.put_env("SLIPDOCK_TOKEN", "test-token")

    on_exit(fn ->
      Enum.each(saved, fn
        {k, nil} -> System.delete_env(k)
        {k, v} -> System.put_env(k, v)
      end)

      File.rm_rf!(home)
    end)
  end

  @start %{
    "id" => 7,
    "label" => "Start",
    "summary" => "Move it to Doing",
    "column_ids" => [],
    "close_after" => false
  }

  defp serve(responses), do: System.put_env("SLIPDOCK_URL", FakeServer.start(responses))

  defp parse(argv), do: OptionParser.parse(argv, strict: SlipdockCLI.switches())

  test "the switches parse: --column repeats, --close-after has a --no- form, --every-list" do
    {opts, ["set-quick-action", "ops", "Start"], []} =
      parse(~w(set-quick-action ops Start --column Doing --column Review --no-close-after))

    assert Keyword.get_values(opts, :column) == ["Doing", "Review"]
    assert opts[:close_after] == false

    {opts, _, []} = parse(~w(set-quick-action ops Start --every-list --close-after))
    assert opts[:every_list] and opts[:close_after]
  end

  test "quick-actions lists the board's buttons, what each does and where it shows" do
    closes = %{
      @start
      | "id" => 8,
        "label" => "Finish",
        "column_ids" => [3],
        "close_after" => true
    }

    serve([{200, JSON.encode!(%{"quick_actions" => [@start, closes]})}])

    out = capture_io(fn -> QuickActions.run("quick-actions", ["ops"], []) end)

    assert_received {:request, "GET", "/api/boards/ops/quick-actions", _}
    assert out =~ "#7  Start  every list\n     Move it to Doing\n"
    assert out =~ "#8  Finish  some lists · closes the card\n"
  end

  test "quick-actions says so when the board has none" do
    serve([{200, JSON.encode!(%{"quick_actions" => []})}])
    out = capture_io(fn -> QuickActions.run("quick-actions", ["ops"], []) end)
    assert out == "this board has no quick actions\n"
  end

  test "new-quick-action sends the label, the words, the lists and close-after" do
    serve([{201, JSON.encode!(%{"quick_action" => @start})}])

    out =
      capture_io(fn ->
        QuickActions.run(
          "new-quick-action",
          ["ops", "Start", "Move", "it", "to", "Doing"],
          column: "Backlog",
          column: "To Do",
          close_after: true
        )
      end)

    assert_received {:request, "POST", "/api/boards/ops/quick-actions", sent}

    assert JSON.decode!(sent) == %{
             "label" => "Start",
             "source" => "Move it to Doing",
             "columns" => ["Backlog", "To Do"],
             "close_after" => true
           }

    assert out == "added quick action #7: Start\nMove it to Doing\n"
  end

  test "new-quick-action --spec sends the spec exactly, with no words" do
    serve([{201, JSON.encode!(%{"quick_action" => @start})}])
    spec = ~s({"actions":[{"type":"move_card","column":"Doing"}]})

    capture_io(fn -> QuickActions.run("new-quick-action", ["ops", "Start"], spec: spec) end)

    assert_received {:request, "POST", "/api/boards/ops/quick-actions", sent}

    assert JSON.decode!(sent) == %{
             "label" => "Start",
             "spec" => %{"actions" => [%{"type" => "move_card", "column" => "Doing"}]}
           }
  end

  test "set-quick-action sends only what changes; --every-list sends no lists" do
    serve([{200, JSON.encode!(%{"quick_action" => %{@start | "label" => "Begin"}})}])

    out =
      capture_io(fn ->
        QuickActions.run("set-quick-action", ["ops", "Start"],
          label: "Begin",
          every_list: true,
          close_after: false
        )
      end)

    assert_received {:request, "PATCH", "/api/boards/ops/quick-actions/Start", sent}
    assert JSON.decode!(sent) == %{"label" => "Begin", "columns" => [], "close_after" => false}
    assert out == "#7 Begin\nMove it to Doing\n"
  end

  test "delete-quick-action removes it by label, encoded in the path" do
    serve([{200, JSON.encode!(%{"ok" => true})}])

    out =
      capture_io(fn -> QuickActions.run("delete-quick-action", ["ops", "Ship it"], []) end)

    assert_received {:request, "DELETE", "/api/boards/ops/quick-actions/Ship%20it", _}
    assert out == "deleted quick action Ship it\n"
  end

  test "run-quick-action with no action lists the card's buttons" do
    serve([{200, JSON.encode!(%{"card_id" => 42, "quick_actions" => [@start]})}])

    out = capture_io(fn -> QuickActions.run("run-quick-action", ["42"], []) end)

    assert_received {:request, "GET", "/api/cards/42/quick-actions", _}
    assert out =~ "#7  Start  every list"
  end

  test "run-quick-action runs it and prints each action's result" do
    reply = %{
      "ran" => true,
      "ok" => false,
      "quick_action" => @start,
      "results" => [
        %{"ok" => true, "message" => "moved to Doing"},
        %{"ok" => false, "message" => "no tag called urgent"}
      ]
    }

    serve([{200, JSON.encode!(reply)}])

    out = capture_io(fn -> QuickActions.run("run-quick-action", ["42", "Start"], []) end)

    assert_received {:request, "POST", "/api/cards/42/quick-actions/Start/run", _}

    assert out ==
             "ran “Start” on #42, but not all of it worked\n" <>
               "  ✓ moved to Doing\n  ✗ no tag called urgent\n"
  end

  test "run-quick-action says why a card that doesn't meet the conditions was left alone" do
    reply = %{
      "ran" => false,
      "ok" => true,
      "quick_action" => @start,
      "reason" => "this card doesn't meet its conditions (if not assigned)",
      "results" => []
    }

    serve([{200, JSON.encode!(reply)}])

    out = capture_io(fn -> QuickActions.run("run-quick-action", ["42", "7"], []) end)

    assert out ==
             "“Start” did nothing on #42: this card doesn't meet its conditions (if not assigned)\n"
  end

  test "--json prints the server's answer as it is" do
    serve([{200, JSON.encode!(%{"quick_actions" => [@start]})}])
    out = capture_io(fn -> QuickActions.run("quick-actions", ["ops"], json: true) end)
    assert JSON.decode!(out)["quick_actions"] == [@start]
  end

  test "every quick-action command is in the help" do
    help = File.read!(Path.expand("../help.txt", __DIR__))

    for cmd <- QuickActions.commands(),
        do: assert(help =~ "  #{cmd} <", "#{cmd} is missing from cli/help.txt")
  end
end

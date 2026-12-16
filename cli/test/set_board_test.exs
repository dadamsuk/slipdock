defmodule SlipdockCLI.SetBoardTest do
  @moduledoc "`set-board --[no-]page-card-features`: what it parses and sends."
  # Sync: sets HOME and the SLIPDOCK_* variables, which are one environment
  # for the whole VM.
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias SlipdockCLI.{Boards, FakeServer}

  setup do
    home = Path.join(System.tmp_dir!(), "slipdock-setboard-#{System.unique_integer([:positive])}")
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

  defp serve(responses), do: System.put_env("SLIPDOCK_URL", FakeServer.start(responses))

  @updated ~s({"board":{"id":3,"name":"Docs"}})

  test "--no-page-card-features parses as a boolean switch" do
    {opts, ["set-board", "docs"], []} =
      OptionParser.parse(["set-board", "docs", "--no-page-card-features"],
        strict: SlipdockCLI.switches()
      )

    assert opts[:page_card_features] == false
  end

  test "--no-page-card-features sends false for the board" do
    serve([{200, @updated}])

    out = capture_io(fn -> Boards.run("set-board", ["docs"], page_card_features: false) end)

    assert out =~ "updated board #3: Docs"
    assert_received {:request, "PATCH", "/api/boards/docs", body}
    assert JSON.decode!(body) == %{"page_card_features" => false}
  end

  test "--page-card-features turns them back on" do
    serve([{200, @updated}])

    capture_io(fn -> Boards.run("set-board", ["docs"], page_card_features: true) end)

    assert_received {:request, "PATCH", "/api/boards/docs", body}
    assert JSON.decode!(body) == %{"page_card_features" => true}
  end

  test "--close-on-complete and --no-close-on-complete send the board's setting (#3473)" do
    {opts, ["set-board", "docs"], []} =
      OptionParser.parse(["set-board", "docs", "--close-on-complete"],
        strict: SlipdockCLI.switches()
      )

    assert opts[:close_on_complete] == true

    serve([{200, @updated}, {200, @updated}])
    capture_io(fn -> Boards.run("set-board", ["docs"], close_on_complete: true) end)
    assert_received {:request, "PATCH", "/api/boards/docs", body}
    assert JSON.decode!(body) == %{"close_on_complete" => true}

    capture_io(fn -> Boards.run("set-board", ["docs"], close_on_complete: false) end)
    assert_received {:request, "PATCH", "/api/boards/docs", body}
    assert JSON.decode!(body) == %{"close_on_complete" => false}
  end

  test "--editors-may-share and --no-editors-may-share send the board's setting (#3558)" do
    {opts, ["set-board", "docs"], []} =
      OptionParser.parse(["set-board", "docs", "--no-editors-may-share"],
        strict: SlipdockCLI.switches()
      )

    assert opts[:editors_may_share] == false

    serve([{200, @updated}, {200, @updated}])
    capture_io(fn -> Boards.run("set-board", ["docs"], editors_may_share: true) end)
    assert_received {:request, "PATCH", "/api/boards/docs", body}
    assert JSON.decode!(body) == %{"editors_may_share" => true}

    capture_io(fn -> Boards.run("set-board", ["docs"], editors_may_share: false) end)
    assert_received {:request, "PATCH", "/api/boards/docs", body}
    assert JSON.decode!(body) == %{"editors_may_share" => false}
  end

  test "--review-limit N sends the tree's review limit, 0 turning it off (#4947)" do
    {opts, ["set-board", "docs"], []} =
      OptionParser.parse(["set-board", "docs", "--review-limit", "10"],
        strict: SlipdockCLI.switches()
      )

    assert opts[:review_limit] == 10

    serve([{200, @updated}, {200, @updated}])
    capture_io(fn -> Boards.run("set-board", ["docs"], review_limit: 10) end)
    assert_received {:request, "PATCH", "/api/boards/docs", body}
    assert JSON.decode!(body) == %{"review_limit" => 10}

    capture_io(fn -> Boards.run("set-board", ["docs"], review_limit: 0) end)
    assert_received {:request, "PATCH", "/api/boards/docs", body}
    assert JSON.decode!(body) == %{"review_limit" => 0}
  end

  test "--review-limit that isn't a number is refused before anything is sent" do
    assert {_opts, _args, [{"--review-limit", "many"}]} =
             OptionParser.parse(["set-board", "docs", "--review-limit", "many"],
               strict: SlipdockCLI.switches()
             )
  end

  test "--rejection-trip N --rejection-window M send the tree's rejection trip (#4948)" do
    {opts, ["set-board", "docs"], []} =
      OptionParser.parse(
        ["set-board", "docs", "--rejection-trip", "3", "--rejection-window", "5"],
        strict: SlipdockCLI.switches()
      )

    assert {opts[:rejection_trip], opts[:rejection_window]} == {3, 5}

    serve([{200, @updated}, {200, @updated}])

    capture_io(fn ->
      Boards.run("set-board", ["docs"], rejection_trip: 3, rejection_window: 5)
    end)

    assert_received {:request, "PATCH", "/api/boards/docs", body}
    assert JSON.decode!(body) == %{"rejection_trip" => 3, "rejection_window" => 5}

    capture_io(fn -> Boards.run("set-board", ["docs"], rejection_trip: 0) end)
    assert_received {:request, "PATCH", "/api/boards/docs", body}
    assert JSON.decode!(body) == %{"rejection_trip" => 0}
  end

  test "--error-signals on|off sends the tree's Error signals switch (#4941)" do
    {opts, ["set-board", "docs"], []} =
      OptionParser.parse(["set-board", "docs", "--error-signals", "on"],
        strict: SlipdockCLI.switches()
      )

    assert opts[:error_signals] == "on"

    serve([{200, @updated}, {200, @updated}])

    capture_io(fn -> Boards.run("set-board", ["docs"], error_signals: "on") end)
    assert_received {:request, "PATCH", "/api/boards/docs", body}
    assert JSON.decode!(body) == %{"error_signals" => true}

    capture_io(fn -> Boards.run("set-board", ["docs"], error_signals: "OFF") end)
    assert_received {:request, "PATCH", "/api/boards/docs", body}
    assert JSON.decode!(body) == %{"error_signals" => false}
  end

  test "--rejection-window M alone is a change to send" do
    serve([{200, @updated}])
    capture_io(fn -> Boards.run("set-board", ["docs"], rejection_window: 20) end)
    assert_received {:request, "PATCH", "/api/boards/docs", body}
    assert JSON.decode!(body) == %{"rejection_window" => 20}
  end

  test "--rejection-trip that isn't a number is refused before anything is sent" do
    assert {_opts, _args, [{"--rejection-trip", "lots"}]} =
             OptionParser.parse(["set-board", "docs", "--rejection-trip", "lots"],
               strict: SlipdockCLI.switches()
             )
  end

  test "--waiting-unowned and --no-waiting-unowned send the board's setting (#4373)" do
    {opts, ["set-board", "docs"], []} =
      OptionParser.parse(["set-board", "docs", "--waiting-unowned"],
        strict: SlipdockCLI.switches()
      )

    assert opts[:waiting_unowned] == true

    serve([{200, @updated}, {200, @updated}])
    capture_io(fn -> Boards.run("set-board", ["docs"], waiting_unowned: true) end)
    assert_received {:request, "PATCH", "/api/boards/docs", body}
    assert JSON.decode!(body) == %{"waiting_unowned" => true}

    capture_io(fn -> Boards.run("set-board", ["docs"], waiting_unowned: false) end)
    assert_received {:request, "PATCH", "/api/boards/docs", body}
    assert JSON.decode!(body) == %{"waiting_unowned" => false}
  end

  test "--wiki-sort goes to the tree's own route, which a writer may use" do
    {opts, ["set-board", "docs"], []} =
      OptionParser.parse(["set-board", "docs", "--wiki-sort", "modified"],
        strict: SlipdockCLI.switches()
      )

    assert opts[:wiki_sort] == "modified"
    serve([{200, @updated}])

    out = capture_io(fn -> Boards.run("set-board", ["docs"], wiki_sort: "modified") end)

    assert out =~ "updated board #3: Docs"
    assert_received {:request, "PATCH", "/api/boards/docs/tree", body}
    assert JSON.decode!(body) == %{"sort" => "modified"}
    refute_received {:request, "PATCH", "/api/boards/docs", _}
  end

  test "--wiki-sort with another change sends both" do
    serve([{200, @updated}, {200, @updated}])

    capture_io(fn -> Boards.run("set-board", ["docs"], wiki_sort: "name", name: "Docs") end)

    assert_received {:request, "PATCH", "/api/boards/docs/tree", _}
    assert_received {:request, "PATCH", "/api/boards/docs", body}
    assert JSON.decode!(body) == %{"name" => "Docs"}
  end

  test "--default-view parses as a string and sends it" do
    {opts, ["set-board", "docs"], []} =
      OptionParser.parse(["set-board", "docs", "--default-view", "wiki"],
        strict: SlipdockCLI.switches()
      )

    assert opts[:default_view] == "wiki"

    serve([{200, @updated}])
    capture_io(fn -> Boards.run("set-board", ["docs"], default_view: "wiki") end)

    assert_received {:request, "PATCH", "/api/boards/docs", body}
    assert JSON.decode!(body) == %{"default_view" => "wiki"}
  end

  test "the board heading says what a board opens on, unless it is the board" do
    board = %{
      "id" => 3,
      "name" => "Docs",
      "code" => "docs",
      "color" => "indigo",
      "columns" => [],
      "tags" => []
    }

    out = capture_io(fn -> SlipdockCLI.Render.board(Map.put(board, "default_view", "wiki")) end)
    assert out =~ "opens on wiki"

    out = capture_io(fn -> SlipdockCLI.Render.board(Map.put(board, "default_view", "board")) end)
    refute out =~ "opens on"
  end

  test "--[no-]delivery-metrics parses as a switch and sends it (#1134)" do
    {opts, ["set-board", "docs"], []} =
      OptionParser.parse(["set-board", "docs", "--no-delivery-metrics"],
        strict: SlipdockCLI.switches()
      )

    assert opts[:delivery_metrics] == false

    serve([{200, @updated}, {200, @updated}])
    capture_io(fn -> Boards.run("set-board", ["docs"], delivery_metrics: true) end)
    assert_received {:request, "PATCH", "/api/boards/docs", body}
    assert JSON.decode!(body) == %{"delivery_metrics" => true}

    capture_io(fn -> Boards.run("set-board", ["docs"], delivery_metrics: false) end)
    assert_received {:request, "PATCH", "/api/boards/docs", body}
    assert JSON.decode!(body) == %{"delivery_metrics" => false}
  end

  describe "handoff settings (#1212)" do
    test "--handoff-label and --handoff-prompt parse as strings and are sent" do
      {opts, ["set-board", "docs"], []} =
        OptionParser.parse(
          ["set-board", "docs", "--handoff-label", "Parked", "--handoff-prompt", "Be brief."],
          strict: SlipdockCLI.switches()
        )

      serve([{200, @updated}])
      capture_io(fn -> Boards.run("set-board", ["docs"], opts) end)

      assert_received {:request, "PATCH", "/api/boards/docs", body}
      assert JSON.decode!(body) == %{"handoff_label" => "Parked", "handoff_prompt" => "Be brief."}
    end

    test "an empty value is sent, so the board goes back to the default" do
      serve([{200, @updated}])
      capture_io(fn -> Boards.run("set-board", ["docs"], handoff_label: "") end)

      assert_received {:request, "PATCH", "/api/boards/docs", body}
      assert JSON.decode!(body) == %{"handoff_label" => ""}
    end

    test "--handoff-prompt-file sends the file's text, over --handoff-prompt" do
      path = Path.join(System.get_env("HOME"), "prompt.txt")
      File.write!(path, "Write the next step first.\nThen the rest.\n")

      serve([{200, @updated}])

      capture_io(fn ->
        Boards.run("set-board", ["docs"], handoff_prompt: "ignored", handoff_prompt_file: path)
      end)

      assert_received {:request, "PATCH", "/api/boards/docs", body}

      assert JSON.decode!(body) == %{
               "handoff_prompt" => "Write the next step first.\nThen the rest.\n"
             }
    end
  end

  describe "permitted senders (#1289)" do
    test "--inbound-senders parses as a string and is sent as given" do
      {opts, ["set-board", "docs"], []} =
        OptionParser.parse(
          ["set-board", "docs", "--inbound-senders", "ann@example.com,bob@example.com"],
          strict: SlipdockCLI.switches()
        )

      serve([{200, @updated}])
      capture_io(fn -> Boards.run("set-board", ["docs"], opts) end)

      assert_received {:request, "PATCH", "/api/boards/docs", body}
      assert JSON.decode!(body) == %{"inbound_senders" => "ann@example.com,bob@example.com"}
    end

    test "an empty value is sent, so the list is cleared" do
      serve([{200, @updated}])
      capture_io(fn -> Boards.run("set-board", ["docs"], inbound_senders: "") end)

      assert_received {:request, "PATCH", "/api/boards/docs", body}
      assert JSON.decode!(body) == %{"inbound_senders" => ""}
    end

    test "--sensitive-paths sends the list as given (#3519)" do
      serve([{200, @updated}])
      capture_io(fn -> Boards.run("set-board", ["docs"], sensitive_paths: "ci/**,Makefile") end)
      assert_received {:request, "PATCH", "/api/boards/docs", body}
      assert JSON.decode!(body) == %{"sensitive_paths" => "ci/**,Makefile"}
    end
  end

  # #2834: batched releases.
  test "--release-mode and --release-age-cap send the tree's release settings" do
    serve([{200, @updated}])

    capture_io(fn ->
      Boards.run("set-board", ["docs"], release_mode: "on-merge", release_age_cap: "24")
    end)

    assert_received {:request, "PATCH", "/api/boards/docs", body}
    assert JSON.decode!(body) == %{"release_mode" => "on_merge", "release_age_cap_hours" => 24}
  end

  test "--release-age-cap off clears it" do
    serve([{200, @updated}])
    capture_io(fn -> Boards.run("set-board", ["docs"], release_age_cap: "off") end)
    assert_received {:request, "PATCH", "/api/boards/docs", body}
    assert JSON.decode!(body) == %{"release_age_cap_hours" => ""}
  end

  # A usage error halts, so the parse is checked on its own.
  test "off, none and an empty value all clear the cap; hours are a number; unset sends nothing" do
    assert Boards.parse_release_age_cap("off") == ""
    assert Boards.parse_release_age_cap("none") == ""
    assert Boards.parse_release_age_cap("") == ""
    assert Boards.parse_release_age_cap("36") == 36
    assert Boards.parse_release_age_cap(nil) == nil
  end

  test "--release-age-cap that isn't hours is a usage error" do
    assert Boards.parse_release_age_cap("1d") ==
             {:error, ~s(--release-age-cap takes a number of hours or off, not "1d")}

    assert Boards.parse_release_age_cap("12") == 12
    assert Boards.parse_release_age_cap(nil) == nil
  end
end

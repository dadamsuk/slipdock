defmodule SlipdockCLI.AskTest do
  @moduledoc """
  `slipdock ask` and `slipdock search`: what they send the server (`--board`,
  and search's `--folder`, #4378), and what they print.
  """
  # Sync: sets the SLIPDOCK_* variables, which are one environment for the
  # whole VM.
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias SlipdockCLI.{Boards, FakeServer}

  setup do
    saved = Map.new(~w(SLIPDOCK_URL SLIPDOCK_TOKEN KANBAN_TOKEN), &{&1, System.get_env(&1)})
    System.put_env("SLIPDOCK_TOKEN", "test-token")
    System.delete_env("KANBAN_TOKEN")

    on_exit(fn ->
      Enum.each(saved, fn
        {k, nil} -> System.delete_env(k)
        {k, v} -> System.put_env(k, v)
      end)
    end)
  end

  @answer ~s({"question":"q","answer":"Finance are waiting.","searches":["refunds"],"sources":[{"kind":"card","id":57,"title":"Refund rounding","board":"Delivery","found_by":"refunds","url":"/boards/1/cards/57"}]})

  defp serve(responses), do: System.put_env("SLIPDOCK_URL", FakeServer.start(responses))

  test "the words are the question, and no board is sent unless asked for" do
    serve([{200, @answer}])

    out = capture_io(fn -> Boards.run("ask", ["what", "about", "refunds"], []) end)

    assert_received {:request, "POST", "/api/ask", body}
    assert JSON.decode!(body) == %{"q" => "what about refunds"}
    assert out =~ "Finance are waiting."
    assert out =~ "#57"
    assert out =~ "Refund rounding"
  end

  test "--board keeps the question to that board" do
    serve([{200, @answer}])

    capture_io(fn -> Boards.run("ask", ["what", "now"], board: "delivery") end)

    assert_received {:request, "POST", "/api/ask", body}
    assert JSON.decode!(body) == %{"q" => "what now", "board" => "delivery"}
  end

  describe "search --folder" do
    @page ~s({"query":"q","count":1,"results":[{"kind":"page","subject":{"title":"Ferries","url":"/boards/1/wiki/ferries"},"card":null,"page":{"id":7,"code":"W-7","title":"Ferries","slug":"ferries","summary":null,"board":{"id":1,"name":"Knowledge","code":"kb"},"url":"/boards/1/wiki/ferries"},"file":null,"score":0.8,"matches":[{"kind":"page_section","source_id":7,"section":"Timetable","score":0.8,"text":"zanzibar ferry timetable","url":"/boards/1/wiki/ferries"}]}]})

    defp query(path), do: path |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()

    test "--folder sends the folder, and the page found is printed" do
      serve([{200, @page}])

      out = capture_io(fn -> Boards.run("search", ["ferry", "timetable"], folder: "memory/") end)

      assert_received {:request, "GET", "/api/search?" <> _ = path, _}
      assert query(path) == %{"q" => "ferry timetable", "folder" => "memory/"}
      assert out =~ "Ferries"
    end

    test "without --folder, no folder is sent" do
      serve([{200, @page}])

      capture_io(fn -> Boards.run("search", ["ferry"], []) end)

      assert_received {:request, "GET", "/api/search?" <> _ = path, _}
      refute Map.has_key?(query(path), "folder")
    end

    test "an unknown folder's empty answer prints as no results, not an error" do
      serve([{200, ~s({"query":"q","count":0,"results":[]})}])

      out = capture_io(fn -> Boards.run("search", ["ferry"], folder: "nowhere/") end)

      assert_received {:request, "GET", "/api/search?" <> _, _}
      refute out =~ "rror"
    end
  end
end

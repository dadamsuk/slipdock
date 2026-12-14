defmodule SlipdockWeb.InGlanceSettingTest do
  @moduledoc """
  The board setting *Include in At a glance* (`in_glance`, #4754) through
  every door that sets it: the board's settings (Features tab), `PATCH
  /api/boards/:board` and MCP `update_board`, read back in the board JSON
  and `get_board`; and the At a glance page leaving a board switched off
  out, with a link back to its settings.
  """
  use SlipdockWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Slipdock.Fixtures

  alias Slipdock.Boards

  setup %{user: user} do
    board = board_fixture(%{"name" => "Sandbox"}, owner: user)
    todo = Enum.find(board.columns, &(&1.category == "todo"))
    card_fixture(todo, %{"title" => "Try the demo", "due_date" => Date.utc_today()})
    %{board: board}
  end

  defp mcp(conn, tool, args) do
    conn
    |> put_req_header("accept", "application/json")
    |> put_req_header("content-type", "application/json")
    |> post(
      "/mcp",
      Jason.encode!(%{
        jsonrpc: "2.0",
        id: 1,
        method: "tools/call",
        params: %{name: tool, arguments: args}
      })
    )
    |> json_response(200)
    |> Map.fetch!("result")
  end

  test "the Features tab switches it off and on", %{conn: conn, board: board} do
    {:ok, view, _} = live(conn, ~p"/boards/#{board}/settings?tab=features")
    assert has_element?(view, "#settings-panel-features #board-in-glance")

    view |> form("#board-form", board: %{in_glance: "false"}) |> render_submit()
    refute Boards.get_board!(board.id).in_glance

    {:ok, view, _} = live(conn, ~p"/boards/#{board}/settings?tab=features")
    view |> form("#board-form", board: %{in_glance: "true"}) |> render_submit()
    assert Boards.get_board!(board.id).in_glance
  end

  test "the API reads and sets it, and refuses a value that isn't a boolean", %{
    conn: conn,
    board: board
  } do
    conn = put_req_header(conn, "accept", "application/json")

    assert (conn
            |> get(~p"/api/boards/#{board.code}")
            |> json_response(200))["board"][
             "in_glance"
           ] == true

    body =
      conn |> patch(~p"/api/boards/#{board.code}", %{"in_glance" => false}) |> json_response(200)

    assert body["board"]["in_glance"] == false
    refute Boards.get_board!(board.id).in_glance

    assert conn
           |> patch(~p"/api/boards/#{board.code}", %{"in_glance" => "sometimes"})
           |> json_response(422)

    refute Boards.get_board!(board.id).in_glance
  end

  test "MCP update_board sets it and get_board reads it", %{conn: conn, board: board} do
    result = mcp(conn, "update_board", %{board: board.code, in_glance: false})
    refute result["isError"]
    refute Boards.get_board!(board.id).in_glance

    got = mcp(conn, "get_board", %{board: board.code})

    assert got
           |> Map.fetch!("content")
           |> hd()
           |> Map.fetch!("text")
           |> Jason.decode!()
           |> Map.fetch!("in_glance") == false
  end

  test "someone who can only read the board can't switch it off", %{board: board} do
    reader = user_fixture("reader-#{System.unique_integer([:positive])}@example.com")
    share_fixture(board, [reader], "read")

    conn = reader |> conn_as() |> put_req_header("accept", "application/json")

    assert conn |> patch(~p"/api/boards/#{board.code}", %{"in_glance" => false}) |> response(403)
    assert Boards.get_board!(board.id).in_glance
  end

  test "At a glance leaves a board switched off out and links to its settings", %{
    conn: conn,
    board: board
  } do
    {:ok, view, _} = live(conn, ~p"/world")
    assert render(view) =~ "Try the demo"
    refute has_element?(view, "#world-left-off")

    {:ok, _} = Boards.update_board(board, %{"in_glance" => false})

    {:ok, view, _} = live(conn, ~p"/world")
    refute render(view) =~ "Try the demo"
    refute has_element?(view, "#world-board-#{board.id}")

    assert has_element?(
             view,
             ~s|#world-left-off a#world-left-off-#{board.id}[href="/boards/#{board.id}/settings?tab=features"]|,
             "Sandbox"
           )
  end
end

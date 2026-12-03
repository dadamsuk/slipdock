defmodule SlipdockWeb.WaitingUnownedSettingTest do
  @moduledoc """
  The board setting `waiting_unowned` (#4373): whether its owner's Waiting
  on you lists the tree's cards in progress with nobody on them. Off for a
  new board; the owner turns it on from the Features tab (top board only),
  `PATCH /api/boards/:board` or MCP `update_board`, and nobody else may.
  """
  use SlipdockWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Slipdock.Fixtures

  alias Slipdock.{Access, Boards}

  setup %{user: owner} do
    %{board: board_fixture(%{"name" => "Toggle"}, owner: owner)}
  end

  defp mcp(conn, name, args) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post(
      "/mcp",
      Jason.encode!(%{
        jsonrpc: "2.0",
        id: 1,
        method: "tools/call",
        params: %{name: name, arguments: args}
      })
    )
    |> json_response(200)
    |> Map.fetch!("result")
  end

  test "the Features tab turns it on", %{conn: conn, board: board} do
    {:ok, view, _} = live(conn, ~p"/boards/#{board}/settings?tab=features")
    assert has_element?(view, "#settings-panel-features #board-waiting-unowned")

    view
    |> form("#board-form", board: %{waiting_unowned: "true"})
    |> render_submit()

    assert Boards.get_board!(board.id).waiting_unowned
  end

  test "a sub-board's Features tab doesn't offer it: the top board's holds", ctx do
    epic = card_fixture(hd(ctx.board.columns), %{"title" => "Epic"})
    {:ok, t} = Boards.Templates.find_template(nil, "Simple")
    {:ok, sub} = sub_board(epic, t)

    {:ok, view, _} = live(ctx.conn, ~p"/boards/#{sub}/settings?tab=features")
    assert has_element?(view, "#settings-panel-features")
    refute has_element?(view, "#board-waiting-unowned")
  end

  test "the API reads and sets it", %{conn: conn, board: board} do
    conn = put_req_header(conn, "accept", "application/json")

    body = conn |> get(~p"/api/boards/#{board.code}") |> json_response(200)
    assert body["board"]["waiting_unowned"] == false

    body =
      conn
      |> patch(~p"/api/boards/#{board.code}", %{"waiting_unowned" => true})
      |> json_response(200)

    assert body["board"]["waiting_unowned"] == true
    assert Boards.get_board!(board.id).waiting_unowned
  end

  test "someone who may only write can't set it", %{board: board, user: owner} do
    writer = user_fixture("writer-4373@example.com")
    {:ok, _} = Access.grant(board, writer, "write", owner)

    conn =
      writer
      |> conn_as()
      |> put_req_header("accept", "application/json")
      |> patch(~p"/api/boards/#{board.code}", %{"waiting_unowned" => true})

    assert conn.status == 403
    refute Boards.get_board!(board.id).waiting_unowned
  end

  test "MCP update_board sets it", %{conn: conn, board: board} do
    result = mcp(conn, "update_board", %{board: board.id, waiting_unowned: true})
    assert result["isError"] == false, inspect(result["content"])
    assert Boards.get_board!(board.id).waiting_unowned
  end
end

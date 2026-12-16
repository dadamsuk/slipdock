defmodule SlipdockWeb.ReviewLimitSettingTest do
  @moduledoc """
  The review limit (#4947, `Slipdock.Runners.Backpressure`) at every door:
  the root's Agentic Building page (*Hold new automated work while this
  many wait on a person*), `PATCH /api/boards/:board` (so `slipdock
  set-board --review-limit`) and MCP `update_board`, with the board JSON
  reading it. Only the owner sets it, on the root; a sub-board reads its
  root's.
  """
  use SlipdockWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Slipdock.Fixtures

  alias Slipdock.{Access, Boards}

  setup %{user: owner} do
    board = board_fixture(%{"name" => "Pressure", "code" => unique_code()}, owner: owner)
    {:ok, board} = Boards.update_board(board, %{"agentic_building" => true})
    %{board: board}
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

  defp sub(board) do
    epic = card_fixture(hd(board.columns), %{"title" => "Epic"})
    {:ok, t} = Boards.Templates.find_template(nil, "Simple")
    {:ok, sub} = sub_board(epic, t)
    sub
  end

  describe "the Agentic Building page" do
    test "the owner sets it on the root, and the strip says so", %{conn: conn, board: board} do
      {:ok, view, _} = live(conn, ~p"/boards/#{board}/agentic")
      assert has_element?(view, "#agentic-runners #board-review-limit-input")
      assert render(view) =~ "Hold new automated work while this many wait on a person"
      assert has_element?(view, ~s(#agentic-rule-review[data-on="false"]))

      html =
        view
        |> form("#agentic-form", board: %{"review_limit" => "10"})
        |> render_submit()

      assert html =~ "Saved."
      assert Boards.get_board!(board.id).review_limit == 10
      assert has_element?(view, ~s(#agentic-rule-review[data-on="true"]), "at 10")

      html = view |> form("#agentic-form", board: %{"review_limit" => "-2"}) |> render_submit()
      assert html =~ "must be 0 (off) to 1000"
      assert Boards.get_board!(board.id).review_limit == 10
    end

    test "a reader can't save it", %{board: board, user: owner} do
      reader = user_fixture("reader-4947-#{System.unique_integer([:positive])}@example.com")
      {:ok, _} = Access.grant(board, reader, "read", owner)
      {:ok, view, _} = live(conn_as(reader), ~p"/boards/#{board}/agentic")

      assert has_element?(view, "fieldset[disabled] #board-review-limit-input")
      render_submit(view, "save", %{"board" => %{"review_limit" => "5"}})
      assert Boards.get_board!(board.id).review_limit == 0
    end

    test "a sub-board shows the root's, read-only, linking to the root's page", ctx do
      {:ok, _} = Boards.update_board(ctx.board, %{"review_limit" => 4})
      sub = sub(ctx.board)

      {:ok, view, _} = live(ctx.conn, ~p"/boards/#{sub}/agentic")
      refute has_element?(view, "#board-review-limit-input")
      assert has_element?(view, "#board-review-limit-read", "while 4 or more wait on a person")

      assert has_element?(
               view,
               ~s(#board-review-limit [data-role=set-on-root] a[href="/boards/#{ctx.board.id}/agentic"])
             )
    end
  end

  describe "the API" do
    test "reads and sets it; a sub-board reads its root's and refuses it", ctx do
      conn = put_req_header(ctx.conn, "accept", "application/json")

      body = conn |> get(~p"/api/boards/#{ctx.board.code}") |> json_response(200)
      assert body["board"]["review_limit"] == 0

      body =
        conn
        |> patch(~p"/api/boards/#{ctx.board.code}", %{"review_limit" => 12})
        |> json_response(200)

      assert body["board"]["review_limit"] == 12
      assert Boards.get_board!(ctx.board.id).review_limit == 12

      sub = sub(ctx.board)
      body = conn |> get(~p"/api/boards/#{sub.id}") |> json_response(200)
      assert body["board"]["review_limit"] == 12

      conn = patch(conn, ~p"/api/boards/#{sub.id}", %{"review_limit" => 3})
      assert json_response(conn, 422)
      assert Boards.get_board!(sub.id).review_limit == 0
    end

    test "a bad limit is refused", %{conn: conn, board: board} do
      conn =
        conn
        |> put_req_header("accept", "application/json")
        |> patch(~p"/api/boards/#{board.code}", %{"review_limit" => 5000})

      assert json_response(conn, 422)
      assert Boards.get_board!(board.id).review_limit == 0
    end

    test "someone who may only write can't set it", %{board: board, user: owner} do
      writer = user_fixture("writer-4947@example.com")
      {:ok, _} = Access.grant(board, writer, "write", owner)

      conn =
        writer
        |> conn_as()
        |> put_req_header("accept", "application/json")
        |> patch(~p"/api/boards/#{board.code}", %{"review_limit" => 3})

      assert conn.status == 403
      assert Boards.get_board!(board.id).review_limit == 0
    end
  end

  describe "MCP update_board" do
    test "the owner sets it", %{conn: conn, board: board} do
      result = mcp(conn, "update_board", %{board: board.id, review_limit: 6})
      assert result["isError"] == false, inspect(result["content"])
      assert Boards.get_board!(board.id).review_limit == 6
    end

    test "a writer is refused", %{board: board, user: owner} do
      writer = user_fixture("mcp-writer-4947@example.com")
      {:ok, _} = Access.grant(board, writer, "write", owner)

      result = mcp(conn_as(writer), "update_board", %{board: board.id, review_limit: 6})
      assert result["isError"] == true
      assert Boards.get_board!(board.id).review_limit == 0
    end
  end
end

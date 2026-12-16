defmodule SlipdockWeb.RejectionTripSettingTest do
  @moduledoc """
  The rejection trip (#4948, `Slipdock.Runners.Backpressure`) at every
  door: the root's Agentic Building page (*Pause runners when N of the last
  M verdicts are rejections*), `PATCH /api/boards/:board` (so `slipdock
  set-board --rejection-trip N --rejection-window M`) and MCP
  `update_board`, with the board JSON reading it. Only the owner sets it,
  on the root; a sub-board reads its root's. A trip's pause shows the
  banner and a person resumes it from there.
  """
  use SlipdockWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Slipdock.Fixtures

  alias Slipdock.{Access, Boards, Runners}

  setup %{user: owner} do
    board = board_fixture(%{"name" => "Trips", "code" => unique_code()}, owner: owner)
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

  defp trip(board), do: Slipdock.Runners.Backpressure.rejection_trip(Boards.get_board!(board.id))

  describe "the Agentic Building page" do
    test "the owner sets it on the root, and the strip says so", %{conn: conn, board: board} do
      {:ok, view, _} = live(conn, ~p"/boards/#{board}/agentic")
      assert has_element?(view, "#agentic-runners #board-rejection-trip-input")
      assert has_element?(view, "#agentic-runners #board-rejection-window-input")
      assert render(view) =~ "Pause runners when N of the last M verdicts are rejections"
      assert has_element?(view, ~s(#agentic-rule-trip[data-on="false"]))

      html =
        view
        |> form("#agentic-form", board: %{"rejection_trip" => "6", "rejection_window" => "12"})
        |> render_submit()

      assert html =~ "Saved."
      assert trip(board) == {6, 12}
      assert has_element?(view, ~s(#agentic-rule-trip[data-on="true"]), "6 of 12")

      html =
        view
        |> form("#agentic-form", board: %{"rejection_trip" => "13", "rejection_window" => "12"})
        |> render_submit()

      assert html =~ "can&#39;t be more than the window (12)"
      assert trip(board) == {6, 12}
    end

    test "a reader can't save it", %{board: board, user: owner} do
      reader = user_fixture("reader-4948-#{System.unique_integer([:positive])}@example.com")
      {:ok, _} = Access.grant(board, reader, "read", owner)
      {:ok, view, _} = live(conn_as(reader), ~p"/boards/#{board}/agentic")

      assert has_element?(view, "fieldset[disabled] #board-rejection-trip-input")
      render_submit(view, "save", %{"board" => %{"rejection_trip" => "2"}})
      assert trip(board) == {0, 10}
    end

    test "a sub-board shows the root's, read-only, linking to the root's page", ctx do
      sub = sub(ctx.board)
      {:ok, view, _} = live(ctx.conn, ~p"/boards/#{sub}/agentic")
      assert has_element?(view, "#board-rejection-trip-read", "Off: no run of rejections")

      {:ok, _} =
        Boards.update_board(ctx.board, %{"rejection_trip" => 4, "rejection_window" => 8})

      {:ok, view, _} = live(ctx.conn, ~p"/boards/#{sub}/agentic")
      refute has_element?(view, "#board-rejection-trip-input")

      assert has_element?(
               view,
               "#board-rejection-trip-read",
               "The runners pause when 4 of the last 8 verdicts are rejections."
             )

      assert has_element?(
               view,
               ~s(#board-rejection-trip [data-role=set-on-root] a[href="/boards/#{ctx.board.id}/agentic"])
             )
    end
  end

  describe "the API" do
    test "reads and sets it; a sub-board reads its root's and refuses it", ctx do
      conn = put_req_header(ctx.conn, "accept", "application/json")

      body = conn |> get(~p"/api/boards/#{ctx.board.code}") |> json_response(200)
      assert {body["board"]["rejection_trip"], body["board"]["rejection_window"]} == {0, 10}

      body =
        conn
        |> patch(~p"/api/boards/#{ctx.board.code}", %{
          "rejection_trip" => 3,
          "rejection_window" => 5
        })
        |> json_response(200)

      assert {body["board"]["rejection_trip"], body["board"]["rejection_window"]} == {3, 5}
      assert trip(ctx.board) == {3, 5}

      sub = sub(ctx.board)
      body = conn |> get(~p"/api/boards/#{sub.id}") |> json_response(200)
      assert {body["board"]["rejection_trip"], body["board"]["rejection_window"]} == {3, 5}

      for field <- ~w(rejection_trip rejection_window) do
        conn = patch(conn, ~p"/api/boards/#{sub.id}", %{field => 2})

        assert %{"details" => %{^field => ["is set on the tree's root board" <> _]}} =
                 json_response(conn, 422)
      end

      assert {Boards.get_board!(sub.id).rejection_trip,
              Boards.get_board!(sub.id).rejection_window} ==
               {0, 10}
    end

    test "a trip bigger than its window is refused", %{conn: conn, board: board} do
      conn =
        conn
        |> put_req_header("accept", "application/json")
        |> patch(~p"/api/boards/#{board.code}", %{"rejection_trip" => 11})

      assert json_response(conn, 422)
      assert trip(board) == {0, 10}
    end

    test "someone who may only write can't set it", %{board: board, user: owner} do
      writer = user_fixture("writer-4948@example.com")
      {:ok, _} = Access.grant(board, writer, "write", owner)

      conn =
        writer
        |> conn_as()
        |> put_req_header("accept", "application/json")
        |> patch(~p"/api/boards/#{board.code}", %{"rejection_trip" => 3})

      assert conn.status == 403
      assert trip(board) == {0, 10}
    end
  end

  describe "MCP update_board" do
    test "the owner sets it", %{conn: conn, board: board} do
      result =
        mcp(conn, "update_board", %{board: board.id, rejection_trip: 2, rejection_window: 4})

      assert result["isError"] == false, inspect(result["content"])
      assert trip(board) == {2, 4}
    end

    test "a writer is refused", %{board: board, user: owner} do
      writer = user_fixture("mcp-writer-4948@example.com")
      {:ok, _} = Access.grant(board, writer, "write", owner)

      result = mcp(conn_as(writer), "update_board", %{board: board.id, rejection_trip: 2})
      assert result["isError"] == true
      assert trip(board) == {0, 10}
    end

    test "on a sub-board it is refused", %{conn: conn, board: board} do
      sub = sub(board)
      result = mcp(conn, "update_board", %{board: sub.id, rejection_trip: 2})
      assert result["isError"] == true
      assert Boards.get_board!(sub.id).rejection_trip == 0
    end
  end

  test "a trip's pause shows on the board's banner, and the owner resumes it there", ctx do
    {:ok, pause} =
      Runners.pause(
        ctx.board,
        %{"pool" => "dev", "reason" => "3 of the last 5 verdicts were rejections"},
        nil,
        %{kind: "agent", agent: "threshold", via: "server", user_id: nil, job_id: nil}
      )

    {:ok, page, _} = live(ctx.conn, ~p"/boards/#{ctx.board}")

    assert has_element?(
             page,
             "#pause-banner-#{pause.id}",
             "by threshold: 3 of the last 5 verdicts were rejections"
           )

    page |> element("#resume-pause-#{pause.id}") |> render_click()
    assert Runners.pauses(ctx.board) == []
  end
end

defmodule SlipdockWeb.ErrorSignalsTest do
  @moduledoc """
  Error signals at every door (#4941, spec W-3962 §The switch and §The
  endpoint): `POST /api/signals` on the board's deploy token, 404 while the
  tree's switch is off; and the switch itself on the root's Agentic
  Building page, `PATCH /api/boards/:board` (so `slipdock set-board
  --error-signals on|off`) and MCP `update_board`, owner only, root only,
  with the board JSON reading it (export and import:
  `Slipdock.ErrorSignalsPortableTest`).
  """
  use SlipdockWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Slipdock.Fixtures

  alias Slipdock.{Access, Boards, Deployments, Repo}
  alias Slipdock.Boards.Card
  alias Slipdock.Signals.Signal

  setup %{user: owner} do
    board = board_fixture(%{"name" => "Errors", "code" => unique_code()}, owner: owner)
    {:ok, board} = Boards.update_board(board, %{"agentic_building" => true})
    {:ok, token, board} = Deployments.issue_token(board)
    %{board: board, token: token}
  end

  defp on!(board) do
    {:ok, board} = Boards.update_board(board, %{"error_signals" => true})
    board
  end

  defp on?(board), do: Boards.get_board!(board.id).error_signals

  defp tracker(token) do
    build_conn()
    |> put_req_header("accept", "application/json")
    |> put_req_header("authorization", "Bearer " <> token)
  end

  defp post_signal(conn, body), do: post(conn, ~p"/api/signals", body)

  defp signal(fingerprint, extra \\ %{}),
    do: Map.merge(%{"fingerprint" => fingerprint, "title" => "TypeError: boom"}, extra)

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

  describe "POST /api/signals" do
    test "a new signal makes a card (201); the same again counts on it (200)", ctx do
      on!(ctx.board)

      body =
        ctx.token
        |> tracker()
        |> post_signal(signal("fp-1", %{"url" => "https://tracker.example.com/i/1"}))
        |> json_response(201)

      assert %{"result" => "new", "card" => %{"id" => id, "count" => 1, "url" => url}} = body
      assert url =~ "/boards/#{ctx.board.id}/cards/#{id}"
      card = Repo.get!(Card, id)
      assert card.title == "Error: TypeError: boom"
      assert card.origin == "signal"

      body = ctx.token |> tracker() |> post_signal(signal("fp-1")) |> json_response(200)
      assert %{"result" => "counted", "card" => %{"id" => ^id, "count" => 2}} = body
    end

    test "with Error signals off it answers 404 and records nothing", ctx do
      conn = ctx.token |> tracker() |> post_signal(signal("fp-1"))
      assert json_response(conn, 404) == %{"error" => "not found"}
      assert Repo.all(Signal) == []
    end

    test "a sub-board's deploy token follows the root's switch", ctx do
      sub = sub(ctx.board)
      {:ok, sub_token, _} = Deployments.issue_token(sub)

      assert sub_token |> tracker() |> post_signal(signal("fp-1")) |> json_response(404)
      on!(ctx.board)
      assert sub_token |> tracker() |> post_signal(signal("fp-1")) |> json_response(201)
    end

    test "no token, an API token or a wrong deploy token is refused", ctx do
      on!(ctx.board)

      conn =
        build_conn() |> put_req_header("accept", "application/json") |> post_signal(signal("a"))

      assert json_response(conn, 401)["error"] =~ "deploy token"

      # The owner's own API token can't post one.
      conn = ctx.conn |> put_req_header("accept", "application/json") |> post_signal(signal("a"))
      assert json_response(conn, 401)

      assert "sdd_nope" |> tracker() |> post_signal(signal("a")) |> json_response(401)
      assert Repo.all(Signal) == []
    end

    test "a revoked token is refused", ctx do
      on!(ctx.board)
      {:ok, _} = Deployments.revoke_token(Boards.get_board!(ctx.board.id))
      assert ctx.token |> tracker() |> post_signal(signal("a")) |> json_response(401)
    end

    test "each bad field is named (422)", ctx do
      on!(ctx.board)
      conn = tracker(ctx.token)

      for {body, field} <- [
            {%{"title" => "t"}, "fingerprint"},
            {%{"fingerprint" => String.duplicate("f", 201), "title" => "t"}, "fingerprint"},
            {%{"fingerprint" => "f"}, "title"},
            {signal("f", %{"url" => "http://tracker.example.com/1"}), "url"},
            {signal("f", %{"seen_at" => "last tuesday"}), "seen_at"},
            {signal("f", %{"message" => %{"nested" => true}}), "message"}
          ] do
        assert %{"field" => ^field} = conn |> post_signal(body) |> json_response(422)
      end

      assert Repo.all(Signal) == []
    end

    test "fields are cut as the spec says", ctx do
      on!(ctx.board)

      %{"card" => %{"id" => id}} =
        ctx.token
        |> tracker()
        |> post_signal(%{
          "fingerprint" => "fp-cut",
          "title" => String.duplicate("t", 300) <> "\nsecond line",
          "message" => String.duplicate("m", 5000)
        })
        |> json_response(201)

      card = Repo.get!(Card, id)
      assert card.title == "Error: " <> String.slice(String.duplicate("t", 300), 0, 193)
      refute card.description =~ String.duplicate("m", 4097)
      assert card.description =~ String.duplicate("m", 4096)
      refute card.description =~ "second line"
    end

    test "a non-production environment is accepted and ignored (202)", ctx do
      on!(ctx.board)

      body =
        ctx.token
        |> tracker()
        |> post_signal(signal("fp-1", %{"environment" => "staging"}))
        |> json_response(202)

      assert body == %{"ignored" => "environment"}
      assert Repo.all(Signal) == []
    end

    test "past the cap it answers 202 dropped", ctx do
      on!(ctx.board)
      conn = tracker(ctx.token)
      for n <- 1..5, do: assert(conn |> post_signal(signal("fp-#{n}")) |> json_response(201))

      assert conn |> post_signal(signal("fp-6")) |> json_response(202) == %{"dropped" => "cap"}
      assert Repo.aggregate(Signal, :count) == 5
    end
  end

  describe "the Agentic Building page" do
    test "the owner turns it on and off on the root", %{conn: conn, board: board} do
      {:ok, view, _} = live(conn, ~p"/boards/#{board}/agentic")
      assert has_element?(view, "#agentic-runners #board-error-signals-input")
      assert has_element?(view, ~s(#agentic-rule-signals[data-on="false"]))

      html =
        view
        |> form("#agentic-form", board: %{"error_signals" => "true"})
        |> render_submit()

      assert html =~ "Saved."
      assert on?(board)
      assert has_element?(view, ~s(#agentic-rule-signals[data-on="true"]))

      view |> form("#agentic-form", board: %{"error_signals" => "false"}) |> render_submit()
      refute on?(board)
    end

    test "a reader can't save it", %{board: board, user: owner} do
      reader = user_fixture("reader-4941-#{System.unique_integer([:positive])}@example.com")
      {:ok, _} = Access.grant(board, reader, "read", owner)
      {:ok, view, _} = live(conn_as(reader), ~p"/boards/#{board}/agentic")

      render_submit(view, "save", %{"board" => %{"error_signals" => "true"}})
      refute on?(board)
    end

    test "a sub-board shows the root's, read-only", %{conn: conn, board: board} do
      sub = sub(board)
      on!(board)
      {:ok, view, _} = live(conn, ~p"/boards/#{sub}/agentic")
      refute has_element?(view, "#board-error-signals-input")
      assert has_element?(view, "#board-error-signals-read", "On: production errors come back")
    end
  end

  describe "the API" do
    test "off by default; the owner sets it; a sub-board reads the root's and refuses it", ctx do
      conn = put_req_header(ctx.conn, "accept", "application/json")

      assert conn
             |> get(~p"/api/boards/#{ctx.board.code}")
             |> json_response(200)
             |> get_in(["board", "error_signals"]) == false

      body =
        conn
        |> patch(~p"/api/boards/#{ctx.board.code}", %{"error_signals" => true})
        |> json_response(200)

      assert body["board"]["error_signals"] == true
      assert on?(ctx.board)

      sub = sub(ctx.board)

      assert conn
             |> get(~p"/api/boards/#{sub.id}")
             |> json_response(200)
             |> get_in(["board", "error_signals"]) == true

      conn = patch(conn, ~p"/api/boards/#{sub.id}", %{"error_signals" => true})

      assert %{"details" => %{"error_signals" => ["is set on the tree's root board" <> _]}} =
               json_response(conn, 422)

      assert on?(ctx.board)
    end

    test "someone who may only write can't set it", %{board: board, user: owner} do
      writer = user_fixture("writer-4941@example.com")
      {:ok, _} = Access.grant(board, writer, "write", owner)

      conn =
        writer
        |> conn_as()
        |> put_req_header("accept", "application/json")
        |> patch(~p"/api/boards/#{board.code}", %{"error_signals" => true})

      assert conn.status == 403
      refute on?(board)
    end
  end

  describe "MCP update_board" do
    test "the owner sets it", %{conn: conn, board: board} do
      result = mcp(conn, "update_board", %{board: board.id, error_signals: true})
      assert result["isError"] == false, inspect(result["content"])
      assert on?(board)
    end

    test "a writer is refused", %{board: board, user: owner} do
      writer = user_fixture("mcp-writer-4941@example.com")
      {:ok, _} = Access.grant(board, writer, "write", owner)

      result = mcp(conn_as(writer), "update_board", %{board: board.id, error_signals: true})
      assert result["isError"] == true
      refute on?(board)
    end
  end

  describe "the in-app Guides" do
    test "the boards guide says what Error signals does, its default, who sets it and the endpoint",
         %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/help/boards")
      entry = view |> element("#guide-error-signals") |> render()

      assert entry =~ "Error signals"
      assert entry =~ "Off by default"
      assert entry =~ "root board&#39;s owner" or entry =~ "root board's owner"
      assert entry =~ "POST /api/signals"
      assert entry =~ "deploy token"
    end
  end
end

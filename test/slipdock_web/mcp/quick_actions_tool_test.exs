defmodule SlipdockWeb.MCP.QuickActionsToolTest do
  @moduledoc """
  `quick_actions` (#4527): a card's quick actions over MCP, listed, or one
  run on the card by id or label, for whoever can change the card, with the
  same answer as `POST /api/cards/:id/quick-actions/:action/run`.
  """
  use SlipdockWeb.ConnCase, async: true

  import Slipdock.Fixtures

  alias Slipdock.{Access, Accounts, QuickActions, Repo}
  alias Slipdock.Boards.Card

  setup %{user: user} do
    board = board_fixture(%{"name" => "Quick Desk"}, owner: user)
    [backlog, doing, done | _] = board.columns
    card = card_fixture(backlog, %{"title" => "Ship it"})

    {:ok, start} =
      QuickActions.create(board, %{
        "label" => "Start",
        "spec" => %{"actions" => [%{"type" => "move_card", "column" => doing.name}]}
      })

    {:ok, _elsewhere} =
      QuickActions.create(board, %{
        "label" => "Finish",
        "column_ids" => [doing.id],
        "spec" => %{"actions" => [%{"type" => "move_card", "column" => done.name}]}
      })

    %{board: board, card: card, backlog: backlog, doing: doing, start: start}
  end

  defp call(conn, args) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post(
      "/mcp",
      Jason.encode!(%{
        jsonrpc: "2.0",
        id: 1,
        method: "tools/call",
        params: %{name: "quick_actions", arguments: args}
      })
    )
    |> json_response(200)
    |> Map.fetch!("result")
  end

  defp ok!(result) do
    assert result["isError"] == false, inspect(result["content"])
    mcp_data(result)
  end

  defp error!(result) do
    assert result["isError"] == true
    [%{"text" => text}] = result["content"]
    text
  end

  defp token_conn(user, opts \\ []) do
    {token, _} = Accounts.create_api_token(user, "agent", opts)

    build_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> put_req_header("accept", "application/json")
  end

  defp column_of(card), do: Repo.get!(Card, card.id).column_id

  test "with no run, lists the buttons the card's list shows", %{conn: conn, card: card} do
    data = ok!(call(conn, %{"card" => "#{card.id}"}))
    assert data["card_id"] == card.id
    assert Enum.map(data["quick_actions"], & &1["label"]) == ["Start"]
    assert column_of(card) == card.column_id
  end

  test "run, by label, runs it on the card and says what happened", ctx do
    data = ok!(call(ctx.conn, %{"card" => "#{ctx.card.id}", "run" => "start"}))

    assert data["ran"] and data["ok"]
    assert [%{"ok" => true, "message" => "moved to " <> _}] = data["results"]
    assert column_of(ctx.card) == ctx.doing.id
  end

  test "run by id works too", ctx do
    data = ok!(call(ctx.conn, %{"card" => ctx.card.id, "run" => "#{ctx.start.id}"}))
    assert data["ran"]
    assert column_of(ctx.card) == ctx.doing.id
  end

  test "a button the card doesn't have is refused, naming the ones it has", ctx do
    text = error!(call(ctx.conn, %{"card" => "#{ctx.card.id}", "run" => "Teleport"}))
    assert text =~ "no quick action “Teleport”"
    assert text =~ "“Start”"

    # Finish shows only on cards in Doing.
    text = error!(call(ctx.conn, %{"card" => "#{ctx.card.id}", "run" => "Finish"}))
    assert text =~ "isn't one of this card's quick actions"
    assert column_of(ctx.card) == ctx.backlog.id
  end

  test "a reader can neither list nor run them", ctx do
    reader = user_fixture("qa-reader-#{System.unique_integer([:positive])}@example.com")
    {:ok, _} = Access.grant(ctx.board, reader, "read", ctx.user)
    conn = token_conn(reader)

    assert error!(call(conn, %{"card" => "#{ctx.card.id}"})) =~ "edit"
    assert error!(call(conn, %{"card" => "#{ctx.card.id}", "run" => "Start"})) =~ "edit"
    assert column_of(ctx.card) == ctx.backlog.id
  end

  test "a read-only token can't run one, and says it is the token", ctx do
    conn = token_conn(ctx.user, scope: "read")

    text = error!(call(conn, %{"card" => "#{ctx.card.id}", "run" => "Start"}))
    assert text =~ "read"
    assert column_of(ctx.card) == ctx.backlog.id
  end

  test "is described in under 250 characters, and writes only with run" do
    tool = SlipdockWeb.MCP.Tools.QuickActions
    assert String.length(tool.description()) < 250
    refute tool.writes?(%{"card" => "1"})
    refute tool.writes?(%{"card" => "1", "run" => " "})
    assert tool.writes?(%{"card" => "1", "run" => "Start"})
  end
end

defmodule SlipdockWeb.ReleaseWhenDoneWebTest do
  @moduledoc """
  Release when done (#4182) at the doors: a card marked and cleared over
  REST (create and update), MCP `create_card` and `update_card`, and the
  card panel's checkbox, which shows on a board that releases in batches
  or on a card still marked; the card's JSON carries it only when marked.
  The release it asks for is `Slipdock.ReleaseRequestsTest`'s.
  """
  use SlipdockWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Slipdock.Fixtures

  alias Slipdock.{Accounts, Boards, Repo}
  alias Slipdock.Boards.Card

  setup %{user: user} do
    board = board_fixture(%{"name" => "Batched", "code" => unique_code()}, owner: user)
    [_backlog, todo | _] = board.columns
    card = card_fixture(todo, %{"title" => "Work"})
    {token, _} = Accounts.create_api_token(user, "bot")

    agent =
      build_conn()
      |> put_req_header("accept", "application/json")
      |> put_req_header("authorization", "Bearer " <> token)

    %{board: board, card: card, agent: agent}
  end

  defp mcp_json(conn, tool, args) do
    assert {false, data} = SlipdockWeb.MCPResult.call_mcp_tool(conn, tool, args)
    data
  end

  test "REST marks it on create and update, clears it, and the JSON shows it only when marked",
       ctx do
    created =
      ctx.agent
      |> post(~p"/api/boards/#{ctx.board.id}/cards", %{
        "title" => "Hotfix",
        "release_when_done" => true
      })
      |> json_response(201)

    assert created["card"]["release_when_done"] == true
    assert Repo.get!(Card, created["card"]["id"]).release_when_done

    resp =
      ctx.agent |> get(~p"/api/cards/#{ctx.card.id}") |> json_response(200)

    refute Map.has_key?(resp["card"], "release_when_done")

    resp =
      ctx.agent
      |> patch(~p"/api/cards/#{ctx.card.id}", %{"release_when_done" => true})
      |> json_response(200)

    assert resp["card"]["release_when_done"] == true

    ctx.agent
    |> patch(~p"/api/cards/#{ctx.card.id}", %{"release_when_done" => false})
    |> json_response(200)

    refute Repo.get!(Card, ctx.card.id).release_when_done
  end

  test "MCP create_card and update_card mark and clear it", ctx do
    written =
      mcp_json(ctx.agent, "create_card", %{
        board: ctx.board.code,
        title: "Ship",
        release_when_done: true
      })

    id = written["card"]["id"] || written["id"]
    assert Repo.get!(Card, id).release_when_done

    mcp_json(ctx.agent, "update_card", %{card: ctx.card.id, release_when_done: true})
    assert Repo.get!(Card, ctx.card.id).release_when_done

    mcp_json(ctx.agent, "update_card", %{card: ctx.card.id, release_when_done: false})
    refute Repo.get!(Card, ctx.card.id).release_when_done
  end

  test "the card panel's checkbox shows only on a batched board or a marked card, and sets it",
       ctx do
    {:ok, view, _} = live(ctx.conn, ~p"/boards/#{ctx.board}/cards/#{ctx.card}")
    refute has_element?(view, "#card-release-when-done")

    {:ok, _} = Boards.update_board(ctx.board, %{"release_mode" => "batched"})
    {:ok, view, _} = live(ctx.conn, ~p"/boards/#{ctx.board}/cards/#{ctx.card}")
    refute has_element?(view, "#card-release-when-done[checked]")

    view |> form("#card-meta-form", card: %{"release_when_done" => "true"}) |> render_change()

    assert Repo.get!(Card, ctx.card.id).release_when_done
    assert has_element?(view, "#card-release-when-done[checked]")

    # Back to releasing on merge: a marked card still shows it, to clear it.
    {:ok, _} = Boards.update_board(ctx.board, %{"release_mode" => "on_merge"})
    {:ok, view, _} = live(ctx.conn, ~p"/boards/#{ctx.board}/cards/#{ctx.card}")

    view |> form("#card-meta-form", card: %{"release_when_done" => "false"}) |> render_change()

    refute Repo.get!(Card, ctx.card.id).release_when_done
  end
end

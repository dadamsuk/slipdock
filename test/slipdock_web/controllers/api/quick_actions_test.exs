defmodule SlipdockWeb.API.QuickActionsTest do
  @moduledoc """
  Quick actions over HTTP (#4527): a board's owner lists, adds (from a
  sentence or an exact spec), edits and removes its buttons; whoever can
  change a card lists the card's buttons and runs one. The context's own
  rules are in `test/slipdock/quick_actions_test.exs`.
  """
  use SlipdockWeb.ConnCase, async: true

  import Slipdock.Fixtures

  alias Slipdock.{Access, Accounts, QuickActions, Repo}
  alias Slipdock.Boards.Card

  setup %{conn: conn, user: owner} do
    board = board_fixture(%{"name" => "Quick doors"}, owner: owner)
    [backlog, doing, done | _] = board.columns
    card = card_fixture(backlog, %{"title" => "Ship it"})

    %{
      conn: put_req_header(conn, "accept", "application/json"),
      board: board,
      backlog: backlog,
      doing: doing,
      done: done,
      card: card
    }
  end

  defp with_token(user, opts \\ []) do
    {token, _} = Accounts.create_api_token(user, "agent", opts)

    build_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> put_req_header("accept", "application/json")
  end

  defp person(board, level) do
    user = user_fixture("qa-#{level}-#{System.unique_integer([:positive])}@example.com")
    {:ok, _} = Access.grant(board, user, level, board_owner(board))
    user
  end

  defp board_owner(board), do: Repo.get!(Slipdock.Accounts.User, board.owner_id)

  defp spec_to(column),
    do: %{"actions" => [%{"type" => "move_card", "column" => column.name}]}

  defp add!(ctx, body) do
    ctx.conn
    |> post("/api/boards/#{ctx.board.id}/quick-actions", body)
    |> json_response(201)
    |> Map.fetch!("quick_action")
  end

  describe "a board's quick actions" do
    test "the owner adds one from an exact spec, with no model, and lists it", ctx do
      qa =
        add!(ctx, %{
          "label" => "Start",
          "spec" => spec_to(ctx.doing),
          "columns" => [ctx.backlog.name],
          "close_after" => true
        })

      assert qa["label"] == "Start"
      assert qa["spec"]["actions"] == [%{"type" => "move_card", "column" => ctx.doing.name}]
      assert qa["column_ids"] == [ctx.backlog.id]
      assert qa["close_after"] == true
      # With no sentence, the sentence is what the spec does.
      assert qa["source"] =~ ctx.doing.name
      assert qa["summary"] =~ ctx.doing.name

      listed =
        ctx.conn |> get("/api/boards/#{ctx.board.id}/quick-actions") |> json_response(200)

      assert [%{"id" => id}] = listed["quick_actions"]
      assert id == qa["id"]
    end

    test "the owner adds one from a sentence, which the model reads", ctx do
      Slipdock.AIStub.reply_with(%{"spec" => spec_to(ctx.done)})

      qa = add!(ctx, %{"label" => "Finish", "source" => "Move it to Done"})

      assert qa["source"] == "Move it to Done"
      assert qa["spec"]["actions"] == [%{"type" => "move_card", "column" => ctx.done.name}]
    end

    test "a spec the buttons can't take, an unknown list or no label is a 422 saying why",
         ctx do
      runner = %{"actions" => [%{"type" => "runner", "pool" => "dev"}]}

      conn =
        post(ctx.conn, "/api/boards/#{ctx.board.id}/quick-actions", %{
          "label" => "Send",
          "spec" => runner
        })

      assert json_response(conn, 422)["error"] =~ "spec"

      conn =
        post(ctx.conn, "/api/boards/#{ctx.board.id}/quick-actions", %{
          "label" => "Start",
          "spec" => spec_to(ctx.doing),
          "columns" => ["Nowhere"]
        })

      assert json_response(conn, 422)["error"] =~ "no list “Nowhere”"

      conn =
        post(ctx.conn, "/api/boards/#{ctx.board.id}/quick-actions", %{
          "spec" => spec_to(ctx.doing)
        })

      assert json_response(conn, 422)["error"] =~ "label"
      assert QuickActions.list(ctx.board.id) == []
    end

    test "the owner edits one by label and removes it by id", ctx do
      qa = add!(ctx, %{"label" => "Start", "spec" => spec_to(ctx.doing)})

      edited =
        ctx.conn
        |> patch("/api/boards/#{ctx.board.id}/quick-actions/start", %{
          "label" => "Begin",
          "columns" => [ctx.backlog.id],
          "close_after" => true
        })
        |> json_response(200)
        |> Map.fetch!("quick_action")

      assert edited["id"] == qa["id"]
      assert edited["label"] == "Begin"
      assert edited["column_ids"] == [ctx.backlog.id]
      assert edited["close_after"]

      # `[]` is every list again.
      assert ctx.conn
             |> patch("/api/boards/#{ctx.board.id}/quick-actions/#{qa["id"]}", %{"columns" => []})
             |> json_response(200)
             |> get_in(["quick_action", "column_ids"]) == []

      assert ctx.conn
             |> delete("/api/boards/#{ctx.board.id}/quick-actions/#{qa["id"]}")
             |> json_response(200) == %{"ok" => true}

      assert QuickActions.list(ctx.board.id) == []

      assert ctx.conn
             |> delete("/api/boards/#{ctx.board.id}/quick-actions/#{qa["id"]}")
             |> json_response(404)
    end

    test "a writer may not list, add, edit or remove them: they are the owner's", ctx do
      add!(ctx, %{"label" => "Start", "spec" => spec_to(ctx.doing)})
      writer = with_token(person(ctx.board, "write"))
      path = "/api/boards/#{ctx.board.id}/quick-actions"

      assert json_response(get(writer, path), 403)["error"] =~ "own"

      assert json_response(
               post(writer, path, %{"label" => "X", "spec" => spec_to(ctx.done)}),
               403
             )

      assert json_response(patch(writer, path <> "/start", %{"label" => "Mine"}), 403)
      assert json_response(delete(writer, path <> "/start"), 403)
      assert [%{label: "Start"}] = QuickActions.list(ctx.board.id)
    end

    test "a token confined to read can't add one, and says it is the token", ctx do
      conn =
        post(with_token(ctx.user, scope: "read"), "/api/boards/#{ctx.board.id}/quick-actions", %{
          "label" => "Start",
          "spec" => spec_to(ctx.doing)
        })

      assert json_response(conn, 403)["error"] =~ "token"
      assert QuickActions.list(ctx.board.id) == []
    end
  end

  describe "a card's quick actions" do
    setup ctx do
      start =
        add!(ctx, %{
          "label" => "Start",
          "spec" => spec_to(ctx.doing),
          "columns" => [ctx.backlog.name]
        })

      # Shown only on cards in Doing, so not on this one.
      finish =
        add!(ctx, %{
          "label" => "Finish",
          "spec" => spec_to(ctx.done),
          "columns" => [ctx.doing.name]
        })

      unassigned_only = %{
        "conditions" => [%{"field" => "has_assignee", "op" => "is", "value" => true}],
        "actions" => [%{"type" => "move_card", "column" => ctx.done.name}]
      }

      assigned = add!(ctx, %{"label" => "Close assigned", "spec" => unassigned_only})
      %{start: start, finish: finish, assigned: assigned}
    end

    test "lists the buttons the card shows, for its list", ctx do
      body = ctx.conn |> get("/api/cards/#{ctx.card.id}/quick-actions") |> json_response(200)
      assert body["card_id"] == ctx.card.id
      assert Enum.map(body["quick_actions"], & &1["label"]) == ["Start", "Close assigned"]
    end

    test "a writer runs one by label: the card moves, and the reply says what happened", ctx do
      writer = with_token(person(ctx.board, "write"))

      body =
        writer |> post("/api/cards/#{ctx.card.id}/quick-actions/Start/run") |> json_response(200)

      assert body["ran"] and body["ok"]
      assert [%{"ok" => true, "message" => message}] = body["results"]
      assert message =~ ctx.doing.name
      assert Repo.get!(Card, ctx.card.id).column_id == ctx.doing.id
    end

    test "a card that doesn't meet the conditions is left alone, and the reply says why", ctx do
      body =
        ctx.conn
        |> post("/api/cards/#{ctx.card.id}/quick-actions/#{ctx.assigned["id"]}/run")
        |> json_response(200)

      refute body["ran"]
      assert body["reason"] =~ "doesn't meet its conditions"
      assert Repo.get!(Card, ctx.card.id).column_id == ctx.backlog.id
    end

    test "a button for another list is a 422, and an unknown one a 404", ctx do
      conn = post(ctx.conn, "/api/cards/#{ctx.card.id}/quick-actions/Finish/run")
      assert json_response(conn, 422)["error"] =~ "isn't one of this card's quick actions"

      conn = post(ctx.conn, "/api/cards/#{ctx.card.id}/quick-actions/Nope/run")
      assert json_response(conn, 404)["error"] =~ "quick action"
      assert Repo.get!(Card, ctx.card.id).column_id == ctx.backlog.id
    end

    test "a reader can neither list nor run them, and a read-only token says it is the token",
         ctx do
      reader = with_token(person(ctx.board, "read"))
      assert json_response(get(reader, "/api/cards/#{ctx.card.id}/quick-actions"), 403)
      assert json_response(post(reader, "/api/cards/#{ctx.card.id}/quick-actions/Start/run"), 403)

      scoped = with_token(ctx.user, scope: "read")
      conn = post(scoped, "/api/cards/#{ctx.card.id}/quick-actions/Start/run")
      assert json_response(conn, 403)["error"] =~ "token"

      assert Repo.get!(Card, ctx.card.id).column_id == ctx.backlog.id
    end

    # As every card route answers someone off the board (`Authorize.card/3`).
    test "someone off the board can't run one, and a card that isn't there is a 404", ctx do
      stranger = with_token(user_fixture("qa-stranger@example.com"))

      assert json_response(
               post(stranger, "/api/cards/#{ctx.card.id}/quick-actions/Start/run"),
               403
             )

      assert json_response(post(ctx.conn, "/api/cards/0/quick-actions/Start/run"), 404)

      assert Repo.get!(Card, ctx.card.id).column_id == ctx.backlog.id
    end
  end
end

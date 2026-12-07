defmodule SlipdockWeb.QuickActionsLiveTest do
  @moduledoc """
  Quick actions (#4526) in the web app: added, edited and removed in the
  board settings' Quick actions tab, shown on the top line of an open card
  in the lists they cover, and run on a click, closing the card afterwards
  when the button says to.
  """
  use SlipdockWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Slipdock.Fixtures

  alias Slipdock.{QuickActions, Repo}
  alias Slipdock.Boards.Card
  alias Slipdock.QuickActions.QuickAction

  setup %{user: user} do
    board = board_fixture(%{"name" => "Quick board"}, owner: user)
    [backlog, doing, done | _] = board.columns
    %{board: board, backlog: backlog, doing: doing, done: done}
  end

  defp move_to_done(done) do
    %{
      "spec" => %{
        "conditions" => [%{"field" => "has_assignee", "op" => "is", "value" => false}],
        "actions" => [%{"type" => "move_card", "column" => done.name}]
      }
    }
  end

  defp quick(ctx, attrs) do
    Slipdock.AIStub.reply_with(move_to_done(ctx.done))

    {:ok, action} =
      QuickActions.create(
        ctx.board,
        Map.merge(%{"label" => "Finish", "source" => "Move to Done if not assigned"}, attrs),
        created_by: ctx.user
      )

    action
  end

  describe "the settings tab" do
    test "adds a button from a sentence, with its lists and close", ctx do
      %{conn: conn, board: board, doing: doing} = ctx
      {:ok, view, _} = live(conn, ~p"/boards/#{board}/settings?tab=quick")

      assert has_element?(view, "#settings-panel-quick #quick-actions-empty")
      view |> element("#quick-action-new") |> render_click()

      Slipdock.AIStub.reply_with(move_to_done(ctx.done))

      view
      |> form("#quick-action-form",
        quick: %{
          "label" => "Finish",
          "source" => "Move to Done if not assigned",
          "column_ids" => ["#{doing.id}"],
          "close_after" => "true"
        }
      )
      |> render_submit()

      html = render_async(view)
      assert html =~ "Saved “Finish”"

      assert [action] = QuickActions.list(board.id)
      assert action.label == "Finish"
      assert action.column_ids == [doing.id]
      assert action.close_after
      assert has_element?(view, "#quick-action-#{action.id}", doing.name)
      assert has_element?(view, "#quick-action-#{action.id}", "closes the card")
    end

    test "says why the model couldn't make a button, and keeps what was typed", ctx do
      {:ok, view, _} = live(ctx.conn, ~p"/boards/#{ctx.board}/settings?tab=quick")
      view |> element("#quick-action-new") |> render_click()
      Slipdock.AIStub.reply_with(%{"error" => "There's no list called Shipped."})

      view
      |> form("#quick-action-form", quick: %{"label" => "Ship", "source" => "Move to Shipped"})
      |> render_submit()

      render_async(view)
      assert has_element?(view, "#quick-action-error", "no list called Shipped")
      assert has_element?(view, "#quick-action-label[value=Ship]")
      assert QuickActions.list(ctx.board.id) == []
    end

    test "edits a button's label without asking the model again", ctx do
      action = quick(ctx, %{})
      Slipdock.AIStub.reply_with(%{"error" => "asked again"})
      {:ok, view, _} = live(ctx.conn, ~p"/boards/#{ctx.board}/settings?tab=quick")

      view |> element("#quick-action-edit-#{action.id}") |> render_click()
      assert has_element?(view, "#quick-action-label[value=Finish]")

      view
      |> form("#quick-action-form",
        quick: %{"label" => "Wrap up", "source" => "Move to Done if not assigned"}
      )
      |> render_submit()

      render_async(view)
      assert Repo.get!(QuickAction, action.id).label == "Wrap up"
      assert has_element?(view, "#quick-action-#{action.id}", "Wrap up")
    end

    test "removes a button, asking first", ctx do
      action = quick(ctx, %{})
      {:ok, view, _} = live(ctx.conn, ~p"/boards/#{ctx.board}/settings?tab=quick")

      assert has_element?(view, "#quick-action-delete-#{action.id}[data-confirm]")
      view |> element("#quick-action-delete-#{action.id}") |> render_click()

      assert QuickActions.list(ctx.board.id) == []
      refute has_element?(view, "#quick-action-#{action.id}")
    end

    test "somebody who doesn't own the board can't change its buttons", ctx do
      action = quick(ctx, %{})
      editor = user_fixture("quick.editor@example.com")
      share_fixture(ctx.board, editor, "write")
      # The settings, and so the tab, are the owner's alone.
      case live(conn_as(editor), ~p"/boards/#{ctx.board}/settings?tab=quick") do
        {:ok, view, _} -> refute has_element?(view, "#quick-actions")
        {:error, _} -> :ok
      end

      assert Repo.get!(QuickAction, action.id).label == "Finish"
    end
  end

  describe "the buttons on a card" do
    test "show on the card's top line, above the title, for its list only", ctx do
      everywhere = quick(ctx, %{"label" => "Everywhere"})
      backlog_only = quick(ctx, %{"label" => "Backlog only", "column_ids" => [ctx.backlog.id]})
      card = card_fixture(ctx.doing, %{"title" => "In doing"})

      {:ok, view, _} = live(ctx.conn, ~p"/boards/#{ctx.board}/cards/#{card.id}")

      assert has_element?(view, "#card-quick-actions #card-quick-action-#{everywhere.id}")
      refute has_element?(view, "#card-quick-action-#{backlog_only.id}")

      # The top row comes before the title in the card.
      html = view |> element("#card-modal") |> render()
      {buttons, _} = :binary.match(html, "card-quick-actions")
      {title, _} = :binary.match(html, ~s(id="card-title-form"))
      assert buttons < title
    end

    test "a click runs the button on the card, with no confirmation", ctx do
      action = quick(ctx, %{})
      card = card_fixture(ctx.doing)
      {:ok, view, _} = live(ctx.conn, ~p"/boards/#{ctx.board}/cards/#{card.id}")

      refute has_element?(view, "#card-quick-action-#{action.id}[data-confirm]")
      view |> element("#card-quick-action-#{action.id}") |> render_click()

      assert Repo.get!(Card, card.id).column_id == ctx.done.id
      assert has_element?(view, "#card-modal")
      assert has_element?(view, "#panel-notice", "Done: “Finish”")
    end

    test "with Close the card after executing, the card closes afterwards", ctx do
      action = quick(ctx, %{"close_after" => "true"})
      card = card_fixture(ctx.doing)
      {:ok, view, _} = live(ctx.conn, ~p"/boards/#{ctx.board}/cards/#{card.id}")

      view |> element("#card-quick-action-#{action.id}") |> render_click()

      assert Repo.get!(Card, card.id).column_id == ctx.done.id
      assert_patch(view, ~p"/boards/#{ctx.board}")
      refute has_element?(view, "#card-modal")
    end

    test "a card that doesn't meet the conditions is left alone, and says so", ctx do
      action = quick(ctx, %{"close_after" => "true"})
      card = card_fixture(ctx.doing)

      {:ok, _} =
        Slipdock.Policy.as_system("a test fixture", fn ->
          Slipdock.Boards.Cards.update_card(card, %{"assignee_id" => ctx.user.id})
        end)

      {:ok, view, _} = live(ctx.conn, ~p"/boards/#{ctx.board}/cards/#{card.id}")
      view |> element("#card-quick-action-#{action.id}") |> render_click()

      assert Repo.get!(Card, card.id).column_id == ctx.doing.id
      assert has_element?(view, "#panel-notice", "did nothing")
      # Nothing ran, so the card stays open.
      assert has_element?(view, "#card-modal")
    end

    test "a commenter sees no buttons, and a forged click changes nothing", ctx do
      action = quick(ctx, %{})
      card = card_fixture(ctx.doing)
      commenter = user_fixture("quick.commenter@example.com")
      share_fixture(ctx.board, commenter, "comment")

      {:ok, view, _} = live(conn_as(commenter), ~p"/boards/#{ctx.board}/cards/#{card.id}")
      refute has_element?(view, "#card-quick-actions")

      view |> with_target("#board-card") |> render_hook("run_quick_action", %{"id" => action.id})
      assert Repo.get!(Card, card.id).column_id == ctx.doing.id
    end
  end
end

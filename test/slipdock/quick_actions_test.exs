defmodule Slipdock.QuickActionsTest do
  @moduledoc """
  Quick actions (#4526): buttons defined in a board's settings, written as
  a sentence the model turns into conditions and actions, and run on a card
  when somebody clicks one.
  """
  use Slipdock.DataCase, async: true

  import Ecto.Query
  import Slipdock.Fixtures

  alias Slipdock.{Boards, QuickActions, Repo}
  alias Slipdock.Automations.Spec
  alias Slipdock.Boards.Card
  alias Slipdock.QuickActions.QuickAction

  setup do
    owner = user_fixture("quick.owner@example.com")
    board = board_fixture(%{"name" => "Quick"}, owner: owner)
    [backlog, doing, done | _] = board.columns
    %{owner: owner, board: board, backlog: backlog, doing: doing, done: done}
  end

  # What the model answers for "Move to Done if not assigned".
  defp done_if_unassigned(done) do
    %{
      "spec" => %{
        "conditions" => [%{"field" => "has_assignee", "op" => "is", "value" => false}],
        "actions" => [%{"type" => "move_card", "column" => done.name}]
      }
    }
  end

  defp quick(ctx, attrs \\ %{}) do
    Slipdock.AIStub.reply_with(done_if_unassigned(ctx.done))

    {:ok, action} =
      QuickActions.create(
        ctx.board,
        Map.merge(%{"label" => "Done", "source" => "Move to Done if not assigned"}, attrs),
        created_by: ctx.owner
      )

    action
  end

  describe "create/3" do
    test "turns the sentence into conditions and actions, and keeps the label, lists and close",
         ctx do
      other = board_fixture(%{"name" => "Elsewhere"})

      action =
        quick(ctx, %{
          "column_ids" => ["#{ctx.backlog.id}", ctx.doing.id, hd(other.columns).id, "x"],
          "close_after" => "true"
        })

      assert action.label == "Done"
      assert action.source == "Move to Done if not assigned"
      assert action.close_after
      # A list on another board, or no list at all, is dropped.
      assert action.column_ids == [ctx.backlog.id, ctx.doing.id]

      assert action.spec == %{
               "conditions" => [%{"field" => "has_assignee", "op" => "is", "value" => false}],
               "actions" => [%{"type" => "move_card", "column" => ctx.done.name}]
             }

      assert QuickAction.summary(action) =~ "move it to #{ctx.done.name}"
      assert [%{id: id}] = QuickActions.list(ctx.board.id)
      assert id == action.id
    end

    test "new buttons go after the ones already there", ctx do
      first = quick(ctx, %{"label" => "One"})
      second = quick(ctx, %{"label" => "Two"})
      assert second.position > first.position
      assert Enum.map(QuickActions.list(ctx.board.id), & &1.label) == ["One", "Two"]
    end

    test "a label and a sentence are both needed", ctx do
      assert {:error, "Give the button a label."} =
               QuickActions.create(ctx.board, %{"label" => " ", "source" => "x"},
                 created_by: ctx.owner
               )

      assert {:error, "Say what the button does."} =
               QuickActions.create(ctx.board, %{"label" => "Go", "source" => ""},
                 created_by: ctx.owner
               )

      assert QuickActions.list(ctx.board.id) == []
    end

    test "a board takes its 20th button and refuses a 21st", ctx do
      assert QuickActions.max_actions() == 20

      for n <- 1..19, do: quick(ctx, %{"label" => "B#{n}"})

      twentieth = quick(ctx, %{"label" => "B20"})
      assert twentieth.label == "B20"
      assert length(QuickActions.list(ctx.board.id)) == 20

      Slipdock.AIStub.reply_with(done_if_unassigned(ctx.done))

      assert {:error, "A board can have at most 20 quick actions."} =
               QuickActions.create(ctx.board, %{"label" => "B21", "source" => "s"},
                 created_by: ctx.owner
               )

      assert length(QuickActions.list(ctx.board.id)) == 20
    end

    test "a label longer than a button holds is refused", ctx do
      Slipdock.AIStub.reply_with(done_if_unassigned(ctx.done))

      assert {:error, message} =
               QuickActions.create(
                 ctx.board,
                 %{
                   "label" => String.duplicate("x", QuickAction.max_label() + 1),
                   "source" => "s"
                 },
                 created_by: ctx.owner
               )

      assert message =~ "label"
      assert QuickActions.list(ctx.board.id) == []
    end

    test "what the model can't do is refused in its words, and nothing is saved", ctx do
      Slipdock.AIStub.reply_with(%{"error" => "There's no list called Shipped."})

      assert {:error, "There's no list called Shipped."} =
               QuickActions.create(ctx.board, %{"label" => "Ship", "source" => "Move to Shipped"},
                 created_by: ctx.owner
               )

      assert QuickActions.list(ctx.board.id) == []
    end

    test "a button can't send the card to a runner", ctx do
      Slipdock.AIStub.reply_with(%{
        "spec" => %{"actions" => [%{"type" => "runner", "pool" => "default"}]}
      })

      assert {:error, message} =
               QuickActions.create(ctx.board, %{"label" => "Build", "source" => "Send to Claude"},
                 created_by: ctx.owner
               )

      assert message =~ "runner"
      assert QuickActions.list(ctx.board.id) == []
    end

    test "a button can only email people who can see the board", ctx do
      Slipdock.AIStub.reply_with(%{
        "spec" => %{"actions" => [%{"type" => "email", "to" => "stranger@example.com"}]}
      })

      assert {:error, message} =
               QuickActions.create(ctx.board, %{"label" => "Tell", "source" => "email stranger"},
                 created_by: ctx.owner
               )

      assert message =~ "stranger@example.com"
      assert QuickActions.list(ctx.board.id) == []
    end
  end

  describe "update/3 and delete/1" do
    test "a new label, lists or close don't ask the model again", ctx do
      action = quick(ctx)
      # Were the model asked, this would refuse the change.
      Slipdock.AIStub.reply_with(%{"error" => "asked again"})

      assert {:ok, updated} =
               QuickActions.update(
                 action,
                 %{"label" => "Finish", "column_ids" => [ctx.doing.id], "close_after" => "true"},
                 created_by: ctx.owner
               )

      assert updated.label == "Finish"
      assert updated.column_ids == [ctx.doing.id]
      assert updated.close_after
      assert updated.spec == action.spec
    end

    test "a new sentence is read again", ctx do
      action = quick(ctx)

      Slipdock.AIStub.reply_with(%{
        "spec" => %{"actions" => [%{"type" => "add_flags", "flags" => ["blocked"]}]}
      })

      assert {:ok, updated} =
               QuickActions.update(action, %{"source" => "Flag it blocked"},
                 created_by: ctx.owner
               )

      assert updated.source == "Flag it blocked"
      assert updated.spec["actions"] == [%{"type" => "add_flags", "flags" => ["blocked"]}]
    end

    test "an emptied label is refused and the button kept as it was", ctx do
      action = quick(ctx)

      assert {:error, "Give the button a label."} =
               QuickActions.update(action, %{"label" => ""}, created_by: ctx.owner)

      assert Repo.get!(QuickAction, action.id).label == "Done"
    end

    test "delete removes it", ctx do
      action = quick(ctx)
      assert {:ok, _} = QuickActions.delete(action)
      assert QuickActions.list(ctx.board.id) == []
    end
  end

  describe "for_card/1" do
    test "a card shows the buttons for its list, and those for every list", ctx do
      everywhere = quick(ctx, %{"label" => "Everywhere"})
      doing_only = quick(ctx, %{"label" => "Doing only", "column_ids" => [ctx.doing.id]})

      in_doing = card_fixture(ctx.doing)
      in_backlog = card_fixture(ctx.backlog)

      assert Enum.map(QuickActions.for_card(in_doing), & &1.id) == [everywhere.id, doing_only.id]
      assert Enum.map(QuickActions.for_card(in_backlog), & &1.id) == [everywhere.id]
    end
  end

  describe "run/2" do
    test "runs the actions on the card when its conditions hold", ctx do
      action = quick(ctx)
      card = card_fixture(ctx.doing)

      assert {:ok, [{:ok, "moved to " <> _}]} = QuickActions.run(action, card)
      assert Repo.get!(Card, card.id).column_id == ctx.done.id
    end

    test "does nothing when the card doesn't meet the conditions", ctx do
      action = quick(ctx)
      card = card_fixture(ctx.doing)

      {:ok, _} =
        Slipdock.Policy.as_system("a test fixture", fn ->
          Boards.Cards.update_card(card, %{"assignee_id" => ctx.owner.id})
        end)

      assert {:skipped, [%{"field" => "has_assignee"}]} = QuickActions.run(action, card)
      assert Repo.get!(Card, card.id).column_id == ctx.doing.id
    end

    # #4527's answer to the runner question: a button has no `runner`
    # action, but the move it makes sets off the board's rules as any move
    # does, so a rule on that list sends the card to a runner, its job
    # keyed by the rule.
    test "a button's move sets off a rule that sends the card to a runner", ctx do
      rule =
        rule_fixture(ctx.board, %{
          "trigger" => %{"type" => "card_moved", "to" => ctx.done.name},
          "actions" => [%{"type" => "runner", "pool" => "dev"}]
        })

      action = quick(ctx)
      card = card_fixture(ctx.doing)

      assert {:ok, [{:ok, "moved to " <> _}]} = QuickActions.run(action, card)

      assert [%Slipdock.Runners.Job{rule_id: rule_id, pool: "dev"}] =
               Repo.all(from(j in Slipdock.Runners.Job, where: j.card_id == ^card.id))

      assert rule_id == rule.id
    end

    test "a button the card's list doesn't show isn't run on it", ctx do
      action = quick(ctx, %{"column_ids" => [ctx.backlog.id]})
      card = card_fixture(ctx.doing)

      assert {:error, message} = QuickActions.run(action, card)
      assert message =~ "isn't one of this card's quick actions"
      assert Repo.get!(Card, card.id).column_id == ctx.doing.id
    end

    test "another board's button isn't run on the card", ctx do
      action = quick(ctx)
      other = board_fixture(%{"name" => "Other"})
      card = card_fixture(hd(other.columns))

      assert {:error, _} = QuickActions.run(action, card)
      assert Repo.get!(Card, card.id).column_id == hd(other.columns).id
    end

    test "the change is named after the button in the activity", ctx do
      Slipdock.AIStub.reply_with(%{
        "spec" => %{"actions" => [%{"type" => "comment", "body" => "Pressed {{rule.name}}"}]}
      })

      {:ok, action} =
        QuickActions.create(ctx.board, %{"label" => "Ping", "source" => "comment"},
          created_by: ctx.owner
        )

      card = card_fixture(ctx.doing)
      assert {:ok, [{:ok, _}]} = QuickActions.run(action, card)

      card = card.id |> Boards.Cards.get_card!() |> Repo.preload(:comments)
      assert Enum.any?(card.comments, &(&1.body == "Pressed Ping"))
    end
  end

  describe "an exact spec (#4527)" do
    test "is kept with no model, and the sentence is what it does", ctx do
      spec = %{"actions" => [%{"type" => "move_card", "column" => ctx.done.name}]}

      assert {:ok, action} =
               QuickActions.create(ctx.board, %{"label" => "Finish", "spec" => spec})

      assert action.spec["actions"] == spec["actions"]
      assert action.source =~ ctx.done.name
    end

    test "a new spec on an edit with no sentence rewrites the sentence", ctx do
      action = quick(ctx)
      spec = %{"actions" => [%{"type" => "move_card", "column" => ctx.backlog.name}]}

      assert {:ok, edited} = QuickActions.update(action, %{"spec" => spec})
      assert edited.source =~ ctx.backlog.name
      refute edited.source =~ "if not assigned"
    end

    test "a runner action, or a spec that isn't an object, is refused", ctx do
      runner = %{"actions" => [%{"type" => "runner", "pool" => "dev"}]}

      assert {:error, "The spec " <> _} =
               QuickActions.create(ctx.board, %{"label" => "Send", "spec" => runner})

      assert {:error, "The spec " <> _} =
               QuickActions.create(ctx.board, %{"label" => "Send", "spec" => "move it"})

      assert QuickActions.list(ctx.board.id) == []
    end
  end

  describe "find/2" do
    test "by id or by label in any case, on its own board only", ctx do
      action = quick(ctx, %{"label" => "Ship It"})
      other = board_fixture(%{"name" => "Other"})

      assert QuickActions.find(ctx.board.id, action.id).id == action.id
      assert QuickActions.find(ctx.board.id, "ship it").id == action.id
      assert QuickActions.find(ctx.board.id, "Nope") == nil
      assert QuickActions.find(other.id, action.id) == nil
      assert QuickActions.find(other.id, "Ship It") == nil
    end
  end

  describe "Spec.validate_button/1" do
    test "keeps conditions and actions and takes no trigger" do
      assert {:ok, spec} =
               Spec.validate_button(%{
                 "trigger" => %{"type" => "card_created"},
                 "actions" => [%{"type" => "complete_card", "extra" => 1}]
               })

      assert spec == %{"conditions" => [], "actions" => [%{"type" => "complete_card"}]}
    end

    test "needs an action" do
      assert {:error, _} = Spec.validate_button(%{"actions" => []})
    end
  end
end

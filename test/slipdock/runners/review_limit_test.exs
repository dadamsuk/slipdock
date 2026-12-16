defmodule Slipdock.Runners.ReviewLimitTest do
  @moduledoc """
  The review limit (#4947, W-3963 §The review limit): while the tree has
  `review_limit` or more items waiting on a person, a list send and a new
  build job for a card not in progress wait, saying *Review queue full*
  wherever *WIP full* is said. Verify, merge and audit jobs and work in
  progress are never held, it clears by itself as the count drops, and the
  health monitor doesn't count a feed or runner held this way as idle.
  """
  use Slipdock.DataCase, async: true

  import Ecto.Query
  import Slipdock.Fixtures

  alias Slipdock.{Actor, Automations, Boards, CardState, Overseer, Repo, Runners}
  alias Slipdock.Boards.{Board, Card}
  alias Slipdock.Health.{Context, Settings}
  alias Slipdock.Health.Detectors.IdleFeed
  alias Slipdock.Automations.Rule
  alias Slipdock.Overseer.Checks.IdleCapacity
  alias Slipdock.Overseer.Watch
  alias Slipdock.Runners.{Backpressure, Job, Runner}

  setup do
    owner = user_fixture()
    board = board_fixture(%{"name" => "Backpressure"}, owner: owner)
    [_backlog, todo, doing, _done] = board.columns
    {:ok, runner, _} = Runners.create_runner(board, %{"name" => "box", "pool" => "dev"})
    # Online, so the batch's reasons don't say no runner is.
    Repo.update_all(from(r in Runner, where: r.id == ^runner.id),
      set: [last_seen_at: DateTime.utc_now(:second)]
    )

    %{owner: owner, board: board, todo: todo, doing: doing, runner: runner}
  end

  defp set_limit(board, n),
    do: Repo.update_all(from(b in Board, where: b.id == ^board.id), set: [review_limit: n])

  defp queue(card, kind \\ "build"),
    do: Runners.queue(card, %{pool: "dev", kind: kind, prompt: "go"})

  defp ask(card, owner) do
    {:ok, wait} = Boards.Waits.open_wait(card, Actor.web(owner), %{"needs" => "Which way?"})
    wait
  end

  defp set_card(card, changes) do
    Repo.update_all(from(c in Card, where: c.id == ^card.id), set: changes)
    Repo.reload!(card)
  end

  # `n` cards in Backlog-free To Do, each with an open wait on a person.
  defp waits(ctx, n),
    do: for(i <- 1..n, do: ask(card_fixture(ctx.todo, %{"title" => "Ask #{i}"}), ctx.owner))

  defp list_top(board) do
    rule_fixture(board, %{
      "trigger" => %{"type" => "list_top", "column" => "To Do"},
      "actions" => [%{"type" => "runner", "pool" => "dev"}]
    })
  end

  defp jobs(rule), do: Repo.all(from(j in Job, where: j.rule_id == ^rule.id))

  @full3 "Review queue full: 3 waiting on a person (limit 3)"

  describe "the setting" do
    test "is 0, off, by default, and the root takes 0 to 1000", ctx do
      assert Repo.get!(Board, ctx.board.id).review_limit == 0
      assert Backpressure.review_limit(ctx.board.id) == 0

      assert {:ok, board} = Boards.update_board(ctx.board, %{"review_limit" => 10})
      assert board.review_limit == 10
      assert Backpressure.review_limit(board) == 10

      assert {:error, cs} = Boards.update_board(board, %{"review_limit" => -1})
      assert "must be 0 (off) to 1000" in errors_on(cs).review_limit
      assert {:error, _} = Boards.update_board(board, %{"review_limit" => 1001})

      # Blank or null is off.
      assert {:ok, board} = Boards.update_board(board, %{"review_limit" => nil})
      assert board.review_limit == 0
    end

    test "a sub-board refuses it and reads its root's", ctx do
      epic = card_fixture(ctx.todo, %{"title" => "Epic"})
      {:ok, t} = Boards.Templates.find_template(nil, "Simple")
      {:ok, sub} = sub_board(epic, t)
      set_limit(ctx.board, 7)

      assert {:error, cs} = Boards.update_board(sub, %{"review_limit" => 2})
      assert [message] = errors_on(cs).review_limit
      assert message =~ "is set on the tree's root board"
      assert Backpressure.review_limit(Repo.get!(Board, sub.id)) == 7
    end
  end

  describe "what counts as waiting on a person" do
    test "open waits, held cards and review flags a person clears, each card once", ctx do
      waited = card_fixture(ctx.todo, %{"title" => "Asked"})
      ask(waited, ctx.owner)
      # Held and asked: one item, not two.
      set_card(waited, verify_state: "held")
      card_fixture(ctx.todo, %{"title" => "Held"}) |> set_card(verify_state: "held")
      # Flagged review by hand: a person reviews it.
      card_fixture(ctx.todo, %{"title" => "By hand", "flags" => ["review"]})
      # Pending with no verifier: a person decides.
      card_fixture(ctx.todo, %{"title" => "No verifier", "flags" => ["review"]})
      |> set_card(verify_state: "pending")

      assert Backpressure.waiting_on_people(ctx.board.id) == 4
    end

    test "not review a verifier or the merge runner clears, nor done, archived or plain cards",
         ctx do
      Repo.update_all(from(b in Board, where: b.id == ^ctx.board.id),
        set: [verify_work: true, verify_pool: "verify"]
      )

      card_fixture(ctx.todo, %{"flags" => ["review"]}) |> set_card(verify_state: "pending")
      card_fixture(ctx.todo, %{"flags" => ["review"]}) |> set_card(verify_state: "merging")
      card_fixture(ctx.todo, %{"flags" => ["blocked"]})
      card_fixture(ctx.todo, %{"title" => "Nothing"})

      done = card_fixture(ctx.todo, %{"title" => "Done"})
      ask(done, ctx.owner)
      set_card(done, completed: true)

      gone = card_fixture(ctx.todo, %{"title" => "Archived"})
      ask(gone, ctx.owner)
      set_card(gone, archived_at: DateTime.utc_now(:second))

      assert Backpressure.waiting_on_people(ctx.board.id) == 0
    end

    test "the whole tree counts, sub-boards too", ctx do
      epic = card_fixture(ctx.todo, %{"title" => "Epic"})
      {:ok, t} = Boards.Templates.find_template(nil, "Simple")
      {:ok, sub} = sub_board(epic, t)
      sub = Boards.get_board!(sub.id)
      ask(card_fixture(hd(sub.columns), %{"title" => "Deep"}), ctx.owner)

      assert Backpressure.waiting_on_people(ctx.board.id) == 1
    end

    test "a stand-in card with an open wait doesn't count", ctx do
      original = card_fixture(ctx.todo, %{"title" => "The real one"})
      stand_in = card_fixture(ctx.todo, %{"title" => "Stand-in"})
      ask(stand_in, ctx.owner)
      set_card(stand_in, stand_in_for_id: original.id)

      assert Backpressure.waiting_on_people(ctx.board.id) == 0
    end

    test "the overseer's own conditions don't count", ctx do
      {:ok, _} = Overseer.put_settings(ctx.board, %{"enabled" => true})
      card = card_fixture(ctx.doing, %{"title" => "Slow one"})

      Repo.insert!(%Slipdock.Overseer.Condition{
        board_id: ctx.board.id,
        card_id: card.id,
        check: "slow",
        subject: "card:#{card.id}",
        title: "Slow",
        why: "slow",
        todo: "look",
        opened_at: DateTime.utc_now(:second)
      })

      assert Backpressure.waiting_on_people(ctx.board.id) == 0
    end
  end

  describe "at the limit (3 of 3)" do
    setup ctx do
      set_limit(ctx.board, 3)
      %{waits: waits(ctx, 3)}
    end

    test "a list_top send waits, with nothing queued", ctx do
      card_fixture(ctx.todo, %{"title" => "Next"})
      rule = list_top(ctx.board)

      assert Automations.feed(rule) == {:idle, :review_full}
      assert jobs(rule) == []
      assert Backpressure.review_full(ctx.board.id) == {3, 3}
    end

    test "a list_top send of a card already in progress isn't held", ctx do
      going = card_fixture(ctx.doing, %{"title" => "Under way"})

      rule =
        rule_fixture(ctx.board, %{
          "trigger" => %{"type" => "list_top", "column" => ctx.doing.name},
          "actions" => [%{"type" => "runner", "pool" => "dev"}]
        })

      assert Backpressure.card_held(going) == nil
      assert [%Job{card_id: card_id}] = jobs(rule)
      assert card_id == going.id
    end

    test "a queued job with no card isn't held", ctx do
      job =
        Repo.insert!(%Job{
          board_id: ctx.board.id,
          root_board_id: ctx.board.id,
          pool: "dev",
          kind: "memory",
          prompt: "extract",
          status: "queued"
        })

      assert Runners.held_reason(job, claimant: true) == nil
      assert Runners.held_reasons([job]) == %{}
    end

    test "a new build job waits and says why: its held line, the claim, the state line",
         ctx do
      card = card_fixture(ctx.todo, %{"title" => "Next"})
      {:ok, job} = queue(card)

      assert Runners.claim(ctx.runner) == nil
      assert Repo.reload!(job).status == "queued"
      assert Runners.held_reason(Repo.reload!(job)) == @full3
      assert Runners.held_reasons([Repo.reload!(job)]) == %{job.id => @full3}
      assert Runners.held(ctx.board, "dev") == %{reason: @full3, job: job_ref(job), pause: nil}

      [%{state: state}] = CardState.put([Boards.Cards.get_card!(card.id)], ctx.board)
      assert state.kind == "held"
      assert state.held == @full3
      assert state.line =~ @full3
    end

    test "an empty claim with nothing queued says the tree is held", ctx do
      assert Runners.held(ctx.board, "dev") == %{reason: @full3, job: nil, pause: nil}
    end

    test "over the limit, the line gives the count", ctx do
      ask(card_fixture(ctx.todo, %{"title" => "Fourth"}), ctx.owner)
      {:ok, job} = queue(card_fixture(ctx.todo, %{"title" => "Next"}))

      assert Runners.held_reason(Repo.reload!(job)) ==
               "Review queue full: 4 waiting on a person (limit 3)"
    end

    test "verify, merge, audit, overseer and release jobs are never held", ctx do
      card = card_fixture(ctx.todo, %{"title" => "Submitted"})
      {:ok, verify} = queue(card, "verify")

      for kind <- ["merge", Overseer.kind(), Slipdock.Releases.kind()] do
        {:ok, job} = queue(card_fixture(ctx.todo), kind)
        assert Runners.held_reason(Repo.reload!(job), claimant: true) == nil
        assert Runners.held_reasons([Repo.reload!(job)]) == %{}
      end

      {:ok, audit} = queue(card_fixture(ctx.todo), "verify")
      Repo.update_all(from(j in Job, where: j.id == ^audit.id), set: [audit: true])
      assert Runners.held_reason(Repo.reload!(audit), claimant: true) == nil

      assert %Job{id: id} = Runners.claim(ctx.runner)
      assert id == verify.id
      assert %Job{id: id} = Runners.claim(ctx.runner)
      assert id == audit.id
    end

    test "work already in progress goes on", ctx do
      waiting = card_fixture(ctx.todo, %{"title" => "Not started"})
      {:ok, held} = queue(waiting)
      {:ok, going} = queue(card_fixture(ctx.doing, %{"title" => "Under way"}))

      assert Runners.held_reason(Repo.reload!(going), claimant: true) == nil

      assert Runners.held_reasons([Repo.reload!(going), Repo.reload!(held)]) == %{
               held.id => @full3
             }

      assert %Job{id: id} = Runners.claim(ctx.runner)
      assert id == going.id
      assert Repo.reload!(held).status == "queued"
    end

    test "a person can still drag a held card in, and then its job goes", ctx do
      card = card_fixture(ctx.todo, %{"title" => "By hand"})
      {:ok, job} = queue(card)
      assert Runners.claim(ctx.runner) == nil

      assert :ok = Boards.Cards.move_card(card.id, ctx.doing.id, nil, actor: Actor.web(ctx.owner))
      assert Runners.held_reason(Repo.reload!(job), claimant: true) == nil
      assert %Job{id: id} = Runners.claim(ctx.runner)
      assert id == job.id
    end

    test "answering one wait lets the build go, with nobody lifting the hold", ctx do
      {:ok, job} = queue(card_fixture(ctx.todo, %{"title" => "Next"}))
      assert Runners.claim(ctx.runner) == nil

      {:ok, _} =
        Boards.Waits.answer_wait(hd(ctx.waits), Actor.web(ctx.owner), %{"answer" => "This way"})

      assert Backpressure.review_full(ctx.board.id) == nil
      assert Runners.held_reason(Repo.reload!(job), claimant: true) == nil
      assert %Job{id: id} = Runners.claim(ctx.runner)
      assert id == job.id
    end

    test "the list sends again once the count drops", ctx do
      next = card_fixture(ctx.todo, %{"title" => "Next"})
      rule = list_top(ctx.board)
      assert jobs(rule) == []

      Repo.update_all(from(w in Boards.Wait, where: w.id == ^hd(ctx.waits).id),
        set: [closed_at: DateTime.utc_now(:second)]
      )

      assert {:ok, %Card{id: id}} = Automations.feed(rule)
      assert id == next.id
    end
  end

  describe "under the limit or off" do
    test "2 of 3 holds nothing", ctx do
      set_limit(ctx.board, 3)
      waits(ctx, 2)
      {:ok, job} = queue(card_fixture(ctx.todo, %{"title" => "Next"}))

      assert Backpressure.review_full(ctx.board.id) == nil
      assert %Job{id: id} = Runners.claim(ctx.runner)
      assert id == job.id
    end

    test "0 is off, however much waits", ctx do
      waits(ctx, 3)
      card_fixture(ctx.todo, %{"title" => "Next"})
      rule = list_top(ctx.board)

      assert Backpressure.review_full(ctx.board.id) == nil
      assert [job] = jobs(rule)
      assert Runners.held(ctx.board, "dev") == nil
      assert %Job{id: id} = Runners.claim(ctx.runner)
      assert id == job.id
    end
  end

  describe "the health monitor" do
    defp now, do: DateTime.utc_now(:second)
    defp ago(minutes), do: DateTime.add(now(), -minutes * 60)

    defp seen_runner(board, name, attrs) do
      {:ok, runner, _} = Runners.create_runner(board, %{"name" => name, "pool" => "loop"})
      Repo.update_all(from(r in Runner, where: r.id == ^runner.id), set: attrs)
      Repo.reload!(runner)
    end

    # A feed saved off (so it sends nothing), switched on behind the
    # server's back, quiet for 20 minutes, with a ready card.
    defp quiet_feed(ctx) do
      rule =
        rule_fixture(
          ctx.board,
          %{
            "trigger" => %{"type" => "list_top", "column" => "To Do"},
            "actions" => [%{"type" => "runner", "pool" => "loop"}]
          },
          %{"enabled" => false}
        )

      card_fixture(ctx.todo, %{"title" => "Next up"})

      Repo.update_all(from(r in Rule, where: r.id == ^rule.id),
        set: [enabled: true, updated_at: ago(20)]
      )
    end

    defp idle_feed(board) do
      board = Boards.get_board!(board.id)
      IdleFeed.detect(Context.new(board, now()), Settings.for(%{}, IdleFeed))
    end

    defp idle_capacity(board) do
      {:ok, _} = Overseer.put_settings(board, %{"enabled" => true})
      board = Repo.get!(Board, board.id)

      result =
        Watch.run(board, Overseer.settings(board), DateTime.utc_now(), checks: [IdleCapacity])

      Enum.filter(result.fired, &(&1.check == "idle_capacity"))
    end

    test "idle_feed doesn't call a feed held by the review limit idle", ctx do
      seen_runner(ctx.board, "box2", last_seen_at: now())
      # Asked before the feed is on, so no feed has run since.
      ask(card_fixture(ctx.doing, %{"title" => "Asking"}), ctx.owner)
      quiet_feed(ctx)
      assert [_] = idle_feed(ctx.board)

      set_limit(ctx.board, 1)
      assert idle_feed(ctx.board) == []
    end

    test "idle_capacity doesn't call runners held by the review limit idle", ctx do
      card_fixture(ctx.todo, %{"title" => "Ready and waiting"})
      seen_runner(ctx.board, "idle-one", last_seen_at: now(), inserted_at: ago(60))
      assert [_] = idle_capacity(ctx.board)

      Repo.delete_all(from(c in Overseer.Condition, where: c.board_id == ^ctx.board.id))
      set_limit(ctx.board, 1)
      ask(card_fixture(ctx.doing, %{"title" => "Asking"}), ctx.owner)
      assert idle_capacity(ctx.board) == []
    end
  end

  defp job_ref(job), do: Repo.get!(Job, job.id)
end

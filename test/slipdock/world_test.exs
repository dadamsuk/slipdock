defmodule Slipdock.WorldTest do
  @moduledoc """
  One person's world at a glance (#4733, `Slipdock.World`): the open cards
  that ask for attention ranked by urgency, the counts and the due strip,
  the board bars, the machines with their load and their runners' jobs,
  the runners no machine runs, and the queue. Never another person's
  board, nor one muted or seen only through a saved view.
  """
  use Slipdock.DataCase, async: true

  import Slipdock.Fixtures

  alias Slipdock.{Boards, Machines, Repo, Runners, Work, World}
  alias Slipdock.Runners.{Job, MachineRunners}

  @now ~U[2026-12-12 12:00:00Z]
  @today ~D[2026-12-12]

  setup do
    user = user_fixture()
    board = board_fixture(%{"name" => "Home"}, owner: user)
    todo = Enum.find(board.columns, &(&1.category == "todo"))
    doing = Enum.find(board.columns, &(&1.category == "doing"))
    done = Enum.find(board.columns, &(&1.category == "done"))
    %{user: user, board: board, todo: todo, doing: doing, done: done}
  end

  defp snap(ctx), do: World.snapshot(ctx.user, now: @now)
  defp ids(cards), do: Enum.map(cards, & &1.id)

  describe "to do" do
    test "ranks overdue, then today, then flagged and urgent, and leaves plain backlog out",
         ctx do
      plain = card_fixture(ctx.todo, %{"title" => "Someday"})
      later = card_fixture(ctx.todo, %{"title" => "Later", "due_date" => Date.add(@today, 20)})
      soon = card_fixture(ctx.todo, %{"title" => "Soon", "due_date" => Date.add(@today, 2)})
      today = card_fixture(ctx.todo, %{"title" => "Today", "due_date" => @today})
      late = card_fixture(ctx.todo, %{"title" => "Late", "due_date" => Date.add(@today, -3)})
      critical = card_fixture(ctx.todo, %{"title" => "Fire", "priority" => "critical"})
      flagged = card_fixture(ctx.todo, %{"title" => "Asked"})
      Repo.update!(Ecto.Changeset.change(flagged, flags: ["waiting"]))
      doing = card_fixture(ctx.doing, %{"title" => "Underway"})

      s = snap(ctx)

      assert ids(s.todo) == [
               late.id,
               today.id,
               soon.id,
               critical.id,
               flagged.id,
               doing.id,
               later.id
             ]

      refute plain.id in ids(s.todo)

      bands = Map.new(s.todo, &{&1.id, &1.band})
      assert bands[late.id] == :overdue
      assert bands[today.id] == :today
      assert bands[soon.id] == :soon
      assert bands[critical.id] == :urgent
      assert bands[flagged.id] == :flagged
      assert bands[doing.id] == :doing
      assert bands[later.id] == :later

      late_row = Enum.find(s.todo, &(&1.id == late.id))
      assert late_row.why == ["3d overdue"]
      assert late_row.board == "Home"
      assert late_row.list == ctx.todo.name

      assert s.counts == %{overdue: 1, today: 1, week: 2, doing: 1, flagged: 1, open: 8}
    end

    test "being assigned adds to a card's score, and done, archived and snoozed cards are left out",
         ctx do
      mine =
        card_fixture(ctx.todo, %{
          "title" => "Mine",
          "priority" => "medium",
          "assignee_id" => ctx.user.id
        })

      theirs = card_fixture(ctx.todo, %{"title" => "Theirs", "priority" => "medium"})

      card_fixture(ctx.done, %{"title" => "Shipped", "due_date" => Date.add(@today, -1)})
      gone = card_fixture(ctx.todo, %{"title" => "Archived", "due_date" => @today})
      Repo.update!(Ecto.Changeset.change(gone, archived_at: DateTime.truncate(@now, :second)))
      asleep = card_fixture(ctx.todo, %{"title" => "Snoozed", "due_date" => @today})

      Repo.update!(
        Ecto.Changeset.change(asleep,
          snoozed_until: DateTime.add(@now, 86_400, :second) |> DateTime.truncate(:second)
        )
      )

      s = snap(ctx)

      assert ids(s.todo) == [mine.id, theirs.id]
      assert hd(s.todo).why == ["medium priority", "assigned to you"]
    end

    test "the due strip counts the next 14 days from today, with the overdue beside them", ctx do
      card_fixture(ctx.todo, %{"title" => "A", "due_date" => @today})
      card_fixture(ctx.todo, %{"title" => "B", "due_date" => @today})
      card_fixture(ctx.todo, %{"title" => "C", "due_date" => Date.add(@today, 13)})
      card_fixture(ctx.todo, %{"title" => "D", "due_date" => Date.add(@today, 14)})
      card_fixture(ctx.todo, %{"title" => "E", "due_date" => Date.add(@today, -1)})

      %{due: due} = snap(ctx)

      assert due.overdue == 1
      assert length(due.days) == 14
      assert hd(due.days) == %{date: @today, count: 2}
      assert List.last(due.days) == %{date: Date.add(@today, 13), count: 1}
    end
  end

  describe "whose boards" do
    test "never another person's board, nor a muted one", ctx do
      stranger = user_fixture("stranger-#{System.unique_integer([:positive])}@example.com")
      theirs = board_fixture(%{"name" => "Theirs"}, owner: stranger)
      [col | _] = theirs.columns
      card_fixture(col, %{"title" => "Their secret", "due_date" => @today})

      muted = board_fixture(%{"name" => "Muted"}, owner: ctx.user)
      card_fixture(hd(muted.columns), %{"title" => "Quiet", "due_date" => @today})
      Work.mute(ctx.user, muted)

      s = snap(ctx)

      assert s.todo == []
      assert Enum.map(s.boards, & &1.name) == ["Home"]
    end

    test "a board shared with the person counts, and its sub-boards with it", ctx do
      owner = user_fixture("owner-#{System.unique_integer([:positive])}@example.com")
      shared = board_fixture(%{"name" => "Shared"}, owner: owner)
      share_fixture(shared, [ctx.user], "read")

      card =
        card_fixture(hd(shared.columns), %{"title" => "Theirs, shared", "due_date" => @today})

      epic = card_fixture(ctx.todo, %{"title" => "Epic"})
      {:ok, t} = Boards.Templates.find_template(nil, "Simple")
      {:ok, sub} = sub_board(epic, t)
      sub = Boards.get_board!(sub.id)
      deep = card_fixture(hd(sub.columns), %{"title" => "Deep", "priority" => "high"})

      s = snap(ctx)

      assert card.id in ids(s.todo)
      assert deep.id in ids(s.todo)
      home = Enum.find(s.boards, &(&1.name == "Home"))
      # The epic and its subcard both sit on Home's tree.
      assert home.todo + home.other + home.doing == 2
    end

    test "boards are counted by to do, in progress, other lists and done this week", ctx do
      card_fixture(ctx.todo, %{"title" => "A"})
      card_fixture(ctx.doing, %{"title" => "B"})
      d = card_fixture(ctx.done, %{"title" => "C"})

      Repo.update!(
        Ecto.Changeset.change(d,
          completed: true,
          completed_at: DateTime.add(@now, -3600, :second) |> DateTime.truncate(:second)
        )
      )

      assert [%{name: "Home", todo: 1, doing: 1, other: 0, done_7d: 1}] = snap(ctx).boards
      assert Enum.at(snap(ctx).done_days, -1) == %{date: @today, count: 1}
    end
  end

  describe "boards switched off the page (#4754)" do
    defp switch_off(board), do: Repo.update!(Ecto.Changeset.change(board, in_glance: false))

    test "a top board switched off leaves its cards, bar, dates and jobs out, and is listed",
         ctx do
      demo = board_fixture(%{"name" => "Demo"}, owner: ctx.user)
      col = hd(demo.columns)
      card = card_fixture(col, %{"title" => "Demo task", "due_date" => @today})

      done =
        card_fixture(col, %{"title" => "Demo done"})
        |> Ecto.Changeset.change(
          completed: true,
          completed_at: DateTime.add(@now, -60, :second) |> DateTime.truncate(:second)
        )
        |> Repo.update!()

      job = working_job_fixture(card, %{status: "queued", pool: "dev"})

      on = snap(ctx)
      assert card.id in ids(on.todo)
      assert job.id in Enum.map(on.queued, & &1.id)
      assert "Demo" in Enum.map(on.boards, & &1.name)
      assert on.left_off == []
      assert Enum.at(on.done_days, -1).count == 1
      assert done.completed

      switch_off(demo)
      s = snap(ctx)

      refute card.id in ids(s.todo)
      assert Enum.map(s.boards, & &1.name) == ["Home"]
      assert s.counts.today == 0
      assert Enum.all?(s.due.days, &(&1.count == 0))
      assert Enum.at(s.done_days, -1).count == 0
      assert s.queued == []
      assert s.left_off == [%{id: demo.id, name: "Demo", code: demo.code}]
    end

    test "a sub-board switched off takes the boards under it, and only those", ctx do
      {:ok, t} = Boards.Templates.find_template(nil, "Simple")
      epic = card_fixture(ctx.todo, %{"title" => "Epic"})
      {:ok, sub} = sub_board(epic, t)
      sub = Boards.get_board!(sub.id)
      sub_card = card_fixture(hd(sub.columns), %{"title" => "Experiment", "priority" => "high"})
      {:ok, deep} = sub_board(sub_card, t)
      deep = Boards.get_board!(deep.id)
      deep_card = card_fixture(hd(deep.columns), %{"title" => "Deeper", "priority" => "high"})
      kept = card_fixture(ctx.todo, %{"title" => "Real work", "priority" => "high"})
      job = working_job_fixture(deep_card, %{status: "queued", pool: "dev"})

      switch_off(sub)
      s = snap(ctx)

      assert kept.id in ids(s.todo)
      refute sub_card.id in ids(s.todo)
      refute deep_card.id in ids(s.todo)
      refute job.id in Enum.map(s.queued, & &1.id)
      # Home's bar counts only its own cards: the epic and the real work.
      assert [%{name: "Home", todo: 2}] = s.boards
      # Only the board switched off is listed, not the one under it.
      assert s.left_off == [%{id: sub.id, name: sub.name, code: sub.code}]
    end

    test "jobs finished on a sub-board switched off, or one under it, are not counted", ctx do
      {:ok, t} = Boards.Templates.find_template(nil, "Simple")
      epic = card_fixture(ctx.todo, %{"title" => "Epic"})
      {:ok, sub} = sub_board(epic, t)
      sub = Boards.get_board!(sub.id)
      sub_card = card_fixture(hd(sub.columns), %{"title" => "Experiment"})
      {:ok, deep} = sub_board(sub_card, t)
      deep = Boards.get_board!(deep.id)
      deep_card = card_fixture(hd(deep.columns), %{"title" => "Deeper"})
      kept = card_fixture(ctx.todo, %{"title" => "Real work"})
      finished = DateTime.add(@now, -3600, :second) |> DateTime.truncate(:second)

      for card <- [kept, sub_card, deep_card] do
        working_job_fixture(card, %{status: "done", finished_at: finished})
      end

      working_job_fixture(sub_card, %{status: "failed", finished_at: finished})

      assert snap(ctx).jobs_24h == %{"done" => 3, "failed" => 1}

      switch_off(sub)
      assert snap(ctx).jobs_24h == %{"done" => 1}
    end

    test "a board is on the page unless someone switches it off", ctx do
      assert ctx.board.in_glance
      assert snap(ctx).left_off == []
    end
  end

  describe "runners" do
    setup ctx do
      {:ok, key, _} = Machines.create_enrolment_key(ctx.user, [ctx.board.id])

      {:ok, {_, machine}} =
        Machines.enrol_with_key(key, %{
          "hostname" => "build-box",
          "os" => "linux",
          "arch" => "amd64"
        })

      {:ok, runner} =
        MachineRunners.add_runner(machine, ctx.board, %{
          "pool" => "dev",
          "config" => %{"directory" => "/srv/src/app"}
        })

      Map.merge(ctx, %{machine: machine, runner: runner})
    end

    test "each machine with its load, its runners, where they work and the job each holds", ctx do
      Machines.Vitals.record(
        ctx.machine,
        %{"load1" => "3.0", "cpus" => "4", "mem_total_mb" => "1000", "mem_available_mb" => "250"},
        DateTime.truncate(@now, :second)
      )

      card = card_fixture(ctx.doing, %{"title" => "Being built"})

      job =
        working_job_fixture(card, %{runner_id: ctx.runner.id, pool: "dev", step: "Running tests"})

      queued =
        working_job_fixture(card_fixture(ctx.todo, %{"title" => "Next"}), %{
          status: "queued",
          pool: "dev"
        })

      s = snap(ctx)

      assert [m] = s.machines
      assert m.name == "build-box"
      assert m.vitals == %{load: 3.0, cpus: 4, load_pct: 75, mem_pct: 75, mem_total_mb: 1000}
      assert [r] = m.runners
      assert r.directory == "/srv/src/app"
      assert r.board == "Home"
      assert [%{id: id, card: "Being built", step: "Running tests", board: "Home"}] = r.jobs
      assert id == job.id
      assert [%{id: q, card: "Next"}] = s.queued
      assert q == queued.id
      assert s.elsewhere == []
    end

    test "stale vitals read as unknown; a revoked machine is gone", ctx do
      Machines.Vitals.record(
        ctx.machine,
        %{"load1" => "1"},
        DateTime.add(@now, -3600, :second) |> DateTime.truncate(:second)
      )

      assert [%{vitals: nil}] = snap(ctx).machines

      Repo.update!(
        Ecto.Changeset.change(ctx.machine, revoked_at: DateTime.truncate(@now, :second))
      )

      assert snap(ctx).machines == []
    end

    test "a runner no machine of theirs runs shows under elsewhere only while online or working",
         ctx do
      {:ok, idle, _} = Runners.create_runner(ctx.board, %{"name" => "Session", "pool" => "dev"})
      {:ok, busy, _} = Runners.create_runner(ctx.board, %{"name" => "Script", "pool" => "dev"})

      working_job_fixture(card_fixture(ctx.doing, %{"title" => "Scripted"}), %{runner_id: busy.id})

      assert [%{id: id, jobs: [_]}] = snap(ctx).elsewhere
      assert id == busy.id
      refute idle.id in Enum.map(snap(ctx).elsewhere, & &1.id)
    end

    test "another person's machine and jobs never show", ctx do
      stranger = user_fixture("stranger-#{System.unique_integer([:positive])}@example.com")
      theirs = board_fixture(%{"name" => "Theirs"}, owner: stranger)

      working_job_fixture(card_fixture(hd(theirs.columns), %{"title" => "Theirs"}), %{
        status: "queued"
      })

      s = World.snapshot(stranger, now: @now)
      assert s.machines == []
      assert [%{card: "Theirs"}] = s.queued
      assert Enum.all?(snap(ctx).queued, &(&1.card != "Theirs"))
      assert %Job{} = Repo.get_by!(Job, status: "queued")
    end
  end
end

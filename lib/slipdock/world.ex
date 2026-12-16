defmodule Slipdock.World do
  @moduledoc """
  One person's Slipdock world at a glance (#4733): what they have to do
  across every board, and what their runners are building, on which
  machine, and how loaded that machine is. The At a glance page
  (`SlipdockWeb.WorldLive.Index`, `/world`) draws it; nothing is stored.

  `snapshot/2` reads it for `user` as plain maps:

    * `todo` — the open cards that ask for attention, most urgent first (at
      most `@todo_limit`), each with its `score`, its `band` (the one word
      the page colours it by) and `why`, the reasons that scored. Taken from
      the boards in `boards` below: not archived, not snoozed, not in a
      done, dropped or scheduled list, and not a stand-in. A card scores for
      its due date (overdue, today, within 3 or 7 days), its priority, a flag
      that needs a person (`waiting`, `flagged`, `stuck`, `blocked`;
      `review` a little less), sitting in a doing list, and being assigned
      to `user`. A card that scores nothing (a plain backlog card) is left
      out;
    * `counts` — `overdue`, `today`, `week` (due within 7 days), `doing`,
      `flagged` and `open` (every open card on those boards);
    * `due` — the next 14 days from today in `user`'s timezone, each
      `%{date, count}` of open cards due that day, with `overdue` beside
      them;
    * `boards` — each root board `user` can read and hasn't muted, not
      archived, not a wiki and not switched off the page (`left_off`), with
      its sub-boards: `%{id, name, code,
      todo, doing, other, done_7d}`, open cards in to-do, doing and any
      other list, and cards completed in the last 7 days; busiest first;
    * `done_days` — cards completed on those boards on each of the last 14
      days, oldest first;
    * `machines` — `user`'s live machines: `%{id, name, hostname, os,
      online, vitals (`Slipdock.Machines.Vitals.summary/2`, nil when unknown
      or stale), runners}`, each runner `%{id, name, pool, board, directory,
      online, paused, jobs}` with the jobs it holds now;
    * `elsewhere` — the runners on `user`'s boards that no machine of
      theirs runs (sessions, another person's machine, a script), only
      those online or holding a job;
    * `queued` — the jobs queued on `user`'s boards, oldest first, each
      with `held` (why it isn't handed out, nil when only a runner is
      missing);
    * `jobs_24h` — jobs that finished in the last day, by status;
    * `left_off` — the boards someone switched off the page (#4754, the
      board setting *Include in At a glance*, `in_glance`), `%{id, name,
      code}` by name. A board switched off takes the boards under it with
      it: their cards, bars, due dates and jobs are left out of all the
      above.

  A job is `%{id, kind, status, card_id, card, board_id, board, step,
  since, record}`, `record` its `%Job{}` (for its live log, #4938).
  """

  import Ecto.Query

  require Slipdock.Flow.DoingList, as: DoingList

  alias Slipdock.{Access, Machines, Repo, Runners, Snooze, Timezones, Work}
  alias Slipdock.Accounts.User
  alias Slipdock.Boards.{Board, Card, Column}
  alias Slipdock.Machines.{Machine, Vitals}
  alias Slipdock.Runners.{Job, MachineRunners, Runner}

  @todo_limit 40
  @days 14
  @closed ~w(done dropped scheduled)
  @person_flags ~w(waiting flagged stuck blocked)

  @doc "What `user`'s world looks like now; see the moduledoc. `:now` fixes the clock."
  def snapshot(%User{} = user, opts \\ []) do
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)
    {roots, off_roots} = user |> roots() |> Enum.split_with(& &1.in_glance)
    root_ids = Enum.map(roots, & &1.id)
    {trees, off_subs} = trees(root_ids)

    user
    |> work(roots, trees, now)
    |> Map.merge(runners(user, root_ids, Map.keys(off_subs), now))
    |> Map.put(:left_off, left_off(off_roots, off_subs))
  end

  # The boards switched off the page (#4754), by name: `%{id, name, code}`.
  defp left_off(off_roots, off_subs) do
    off_roots
    |> Enum.map(&%{id: &1.id, name: &1.name, code: &1.code})
    |> Enum.concat(off_subs |> Map.values() |> Enum.reject(&is_nil/1))
    |> Enum.sort_by(&{String.downcase(&1.name || ""), &1.id})
  end

  # What there is to do on `roots`' trees.
  defp work(user, roots, trees, now) do
    tz = Timezones.of(user)
    today = now |> DateTime.shift_zone!(tz) |> DateTime.to_date()
    board_ids = Map.keys(trees)
    cards = open_cards(board_ids, now)
    assigned = assigned_ids(user, Enum.map(cards, & &1.id))
    scored = Enum.map(cards, &score(&1, today, assigned, trees))

    %{
      today: today,
      todo: todo(scored),
      counts: counts(scored),
      due: due_strip(scored, today),
      boards: board_bars(roots, trees, cards, now),
      done_days: done_days(board_ids, today, tz)
    }
  end

  defp todo(scored) do
    scored
    |> Enum.filter(&(&1.score > 0))
    |> Enum.sort_by(&{-&1.score, &1.due || ~D[9999-12-31], &1.id})
    |> Enum.take(@todo_limit)
  end

  # What the runners are doing on `root_ids`' trees, and on `user`'s machines.
  # `off_ids`: the sub-boards left off the page, whose jobs stay off too.
  defp runners(user, root_ids, off_ids, now) do
    {machines, machine_runner_ids} = machines(user, now)
    jobs = open_jobs(root_ids, off_ids)

    by_runner =
      jobs
      |> Enum.filter(&Enum.member?(~w(claimed running), &1.status))
      |> Enum.group_by(& &1.runner_id)

    queued = Enum.filter(jobs, &(&1.status == "queued"))
    held = Runners.held_reasons(queued)

    %{
      machines: Enum.map(machines, &put_jobs(&1, by_runner)),
      elsewhere: elsewhere(root_ids, machine_runner_ids, by_runner),
      queued: Enum.map(queued, &Map.put(job(&1), :held, held[&1.id])),
      jobs_24h: jobs_24h(root_ids, off_ids, now)
    }
  end

  ## Boards ------------------------------------------------------------------

  # The root boards `user` reads whole: not archived, not a wiki, not
  # muted, and not one they see only through a saved view (`:view`), whose
  # other cards they may not read.
  defp roots(user) do
    muted = user |> Work.muted_boards() |> MapSet.new(& &1.id)

    user
    |> Access.list_boards(wiki: false)
    |> Enum.reject(&MapSet.member?(muted, &1.id))
    |> Enum.filter(fn b ->
      level = Access.board_permission(user, b)
      level != :view and Access.can_read?(level)
    end)
  end

  # Every live board of those trees, by id, each with its root's id; and,
  # apart, the sub-boards left off the page (#4754): each one switched off
  # (`in_glance` false) with every board under it, by id, as `%{id, name,
  # code}` when it is the one switched off and `nil` when it is under one.
  defp trees([]), do: {%{}, %{}}

  defp trees(root_ids) do
    boards =
      from(b in Board,
        left_join: pc in Card,
        on: pc.id == b.parent_card_id,
        where: (b.id in ^root_ids or b.root_id in ^root_ids) and is_nil(b.archived_at),
        select: %{
          id: b.id,
          root_id: coalesce(b.root_id, b.id),
          name: b.name,
          code: b.code,
          parent_id: pc.board_id,
          in_glance: b.in_glance
        }
      )
      |> Repo.all()

    off = left_off_ids(boards)
    {on, off_boards} = Enum.split_with(boards, &(not MapSet.member?(off, &1.id)))

    {Map.new(on, &{&1.id, %{root_id: &1.root_id, name: &1.name}}),
     Map.new(off_boards, fn b ->
       {b.id, if(b.in_glance, do: nil, else: %{id: b.id, name: b.name, code: b.code})}
     end)}
  end

  # The ids of the boards switched off and of every board under one.
  defp left_off_ids(boards) do
    children = Enum.group_by(boards, & &1.parent_id, & &1.id)
    seeds = for b <- boards, not b.in_glance, do: b.id
    under(seeds, children, MapSet.new())
  end

  defp under([], _children, acc), do: acc

  defp under([id | rest], children, acc) do
    if MapSet.member?(acc, id),
      do: under(rest, children, acc),
      else: under(Map.get(children, id, []) ++ rest, children, MapSet.put(acc, id))
  end

  ## To do -------------------------------------------------------------------

  defp open_cards([], _now), do: []

  defp open_cards(board_ids, now) do
    from(c in Card,
      join: col in Column,
      on: col.id == c.column_id,
      where:
        c.board_id in ^board_ids and is_nil(c.archived_at) and is_nil(c.stand_in_for_id) and
          not c.completed and (is_nil(col.category) or col.category not in ^@closed),
      select: %{
        id: c.id,
        title: c.title,
        board_id: c.board_id,
        due: c.due_date,
        priority: c.priority,
        flags: c.flags,
        list: col.name,
        category: col.category,
        doing: DoingList.doing?(col.category, col.name)
      }
    )
    |> Snooze.not_snoozed(now)
    |> Repo.all()
    # The fragment is NULL, not false, for a list with no category and
    # another name.
    |> Enum.map(&%{&1 | doing: &1.doing == true})
  end

  defp assigned_ids(_user, []), do: MapSet.new()

  defp assigned_ids(user, card_ids) do
    from(a in "card_assignees",
      where: a.user_id == ^user.id and a.card_id in ^card_ids,
      select: a.card_id
    )
    |> Repo.all()
    |> MapSet.new()
  end

  @doc false
  # A card's urgency: its score, the reasons, and the band it is drawn in.
  def score(card, today, assigned, trees) do
    flags = card.flags || []
    days = card.due && Date.diff(card.due, today)

    parts =
      [
        due_part(days),
        priority_part(card.priority),
        person_flags(flags) != [] && {35, "flagged " <> Enum.join(person_flags(flags), ", ")},
        Enum.member?(flags, "review") && {20, "needs review"},
        card.doing && {30, "in progress"},
        MapSet.member?(assigned, card.id) && {20, "assigned to you"}
      ]
      |> Enum.filter(& &1)

    board = trees[card.board_id]

    Map.merge(card, %{
      score: parts |> Enum.map(&elem(&1, 0)) |> Enum.sum(),
      why: Enum.map(parts, &elem(&1, 1)),
      days: days,
      band: band(days, card, flags),
      board: board && board.name,
      root_id: board && board.root_id,
      flags: flags
    })
  end

  defp due_part(nil), do: nil
  defp due_part(d) when d < 0, do: {100 + min(-d, 30), "#{-d}d overdue"}
  defp due_part(0), do: {90, "due today"}
  defp due_part(d) when d <= 3, do: {70, "due in #{d}d"}
  defp due_part(d) when d <= 7, do: {50, "due in #{d}d"}
  defp due_part(d) when d <= 30, do: {15, "due in #{d}d"}
  defp due_part(_), do: nil

  defp priority_part("critical"), do: {60, "critical"}
  defp priority_part("high"), do: {40, "high priority"}
  defp priority_part("medium"), do: {10, "medium priority"}
  defp priority_part(_), do: nil

  defp band(d, _card, _flags) when is_integer(d) and d < 0, do: :overdue
  defp band(0, _card, _flags), do: :today
  defp band(d, _card, _flags) when is_integer(d) and d <= 7, do: :soon

  defp band(_d, card, flags) do
    cond do
      person_flags(flags) != [] -> :flagged
      Enum.member?(~w(critical high), card.priority) -> :urgent
      card.doing -> :doing
      true -> :later
    end
  end

  defp person_flags(flags), do: Enum.filter(flags, &Enum.member?(@person_flags, &1))

  defp counts(scored) do
    %{
      overdue: Enum.count(scored, &(&1.days != nil and &1.days < 0)),
      today: Enum.count(scored, &(&1.days == 0)),
      week: Enum.count(scored, &(&1.days != nil and &1.days >= 0 and &1.days <= 7)),
      doing: Enum.count(scored, & &1.doing),
      flagged: Enum.count(scored, &(person_flags(&1.flags) != [])),
      open: length(scored)
    }
  end

  defp due_strip(scored, today) do
    by_day = scored |> Enum.filter(& &1.due) |> Enum.frequencies_by(& &1.due)

    %{
      overdue: Enum.count(scored, &(&1.days != nil and &1.days < 0)),
      days:
        for(
          i <- 0..(@days - 1),
          date = Date.add(today, i),
          do: %{date: date, count: Map.get(by_day, date, 0)}
        )
    }
  end

  @todo_lists ~w(todo triage housekeeping)

  defp board_bars(roots, trees, cards, now) do
    by_root = Enum.group_by(cards, &trees[&1.board_id].root_id)
    done = done_this_week(trees, now)

    roots
    |> Enum.map(&board_bar(&1, Map.get(by_root, &1.id, []), Map.get(done, &1.id, 0)))
    |> Enum.sort_by(&{-(&1.doing * 3 + &1.todo + &1.done_7d * 2 + &1.other), &1.name})
  end

  defp board_bar(board, cards, done) do
    {doing, waiting} = Enum.split_with(cards, & &1.doing)
    {todo, other} = Enum.split_with(waiting, &Enum.member?(@todo_lists, &1.category))

    %{
      id: board.id,
      name: board.name,
      code: board.code,
      todo: length(todo),
      doing: length(doing),
      other: length(other),
      done_7d: done
    }
  end

  # Cards completed in the last 7 days, by root board.
  defp done_this_week(trees, _now) when trees == %{}, do: %{}

  defp done_this_week(trees, now) do
    week_ago = DateTime.add(now, -7 * 86_400)
    ids = Map.keys(trees)

    from(c in Card,
      where: c.board_id in ^ids and c.completed and c.completed_at >= ^week_ago,
      select: c.board_id
    )
    |> Repo.all()
    |> Enum.frequencies_by(&trees[&1].root_id)
  end

  defp done_days(board_ids, today, tz) do
    first = Date.add(today, -(@days - 1))

    counts =
      case board_ids do
        [] ->
          %{}

        ids ->
          since = Timezones.to_utc(first, ~T[00:00:00], tz)

          from(c in Card,
            where: c.board_id in ^ids and c.completed and c.completed_at >= ^since,
            select: c.completed_at
          )
          |> Repo.all()
          |> Enum.frequencies_by(&(&1 |> DateTime.shift_zone!(tz) |> DateTime.to_date()))
      end

    for i <- 0..(@days - 1),
        date = Date.add(first, i),
        do: %{date: date, count: Map.get(counts, date, 0)}
  end

  ## Runners -----------------------------------------------------------------

  defp machines(user, now) do
    machines = user |> Machines.list_machines() |> Enum.reject(&Machine.revoked?/1)

    rows =
      Enum.map(machines, fn m ->
        runners = MachineRunners.list_runners(m) |> Repo.preload(:board)

        %{
          id: m.id,
          name: m.name,
          hostname: m.hostname,
          os: m.os,
          online: Machines.online?(m, now),
          vitals: Vitals.summary(m, now),
          runners: Enum.map(runners, &runner/1)
        }
      end)

    {rows, rows |> Enum.flat_map(& &1.runners) |> MapSet.new(& &1.id)}
  end

  defp runner(%Runner{} = r) do
    %{
      id: r.id,
      name: r.name,
      pool: r.pool,
      board: r.board && r.board.name,
      board_id: r.board_id,
      directory: (r.config || %{})["directory"],
      online: Runners.online?(r),
      paused: not is_nil(r.paused_at),
      session: Runner.session?(r),
      jobs: []
    }
  end

  defp put_jobs(machine, by_runner) do
    runners =
      Enum.map(
        machine.runners,
        &%{&1 | jobs: by_runner |> Map.get(&1.id, []) |> Enum.map(fn j -> job(j) end)}
      )

    %{machine | runners: runners}
  end

  defp elsewhere([], _ids, _by_runner), do: []

  defp elsewhere(root_ids, machine_runner_ids, by_runner) do
    from(r in Runner, where: r.board_id in ^root_ids, order_by: [desc: r.id], preload: :board)
    |> Repo.all()
    |> Enum.reject(&MapSet.member?(machine_runner_ids, &1.id))
    |> Enum.map(
      &%{runner(&1) | jobs: by_runner |> Map.get(&1.id, []) |> Enum.map(fn j -> job(j) end)}
    )
    |> Enum.filter(&(&1.online or &1.jobs != []))
  end

  defp open_jobs([], _off_ids), do: []

  defp open_jobs(root_ids, off_ids) do
    from(j in Job,
      where: j.root_board_id in ^root_ids and j.status in ^Job.open_statuses(),
      where: is_nil(j.board_id) or j.board_id not in ^off_ids,
      order_by: [asc: j.id],
      preload: [:card, :board]
    )
    |> Repo.all()
  end

  defp job(%Job{} = j) do
    %{
      id: j.id,
      kind: j.kind,
      status: j.status,
      pool: j.pool,
      card_id: j.card_id,
      card: j.card && j.card.title,
      board_id: j.board_id,
      board: j.board && j.board.name,
      step: j.step,
      since: j.claimed_at || j.inserted_at,
      record: j
    }
  end

  defp jobs_24h([], _off_ids, _now), do: %{}

  defp jobs_24h(root_ids, off_ids, now) do
    since = DateTime.add(now, -86_400)

    from(j in Job,
      where:
        j.root_board_id in ^root_ids and j.status in ^Job.finished_statuses() and
          j.finished_at >= ^since,
      where: is_nil(j.board_id) or j.board_id not in ^off_ids,
      group_by: j.status,
      select: {j.status, count(j.id)}
    )
    |> Repo.all()
    |> Map.new()
  end
end

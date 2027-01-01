defmodule Slipdock.Quality do
  @parts_migration 20_261_105_170_000

  @moduledoc """
  How well agent work goes on a board (#1796, W-2310 §Quality numbers): the
  numbers that say where the loop goes wrong, beside `Slipdock.Dora` (how
  delivery goes) and `Slipdock.Flow` (how work moves). Like them it is only
  worked out when asked for: REST `GET /api/boards/:board/quality`,
  `slipdock quality <board>` and the Visualise page's Quality section.

  Over the last `days` (30 unless asked), for the board and every board
  beneath it:

    * `verified` — the cards accepted in the window (`verify_state` accepted,
      or merging on a board that ships by pull request, decided in the
      window), and of them `first_time_right`: accepted with no rejection
      (a failed merge counts as one, as `verify_rejections` does, but not
      one that found the pull request already merged, #2637) and never
      reopened. `reopened` counts the accepted cards a person reopened at
      some point (the activity log's `reopened` lines): a card that had to
      be reopened was not right first time. `rejections` sums the accepted
      cards' rejections, `per_card` over them, and `in_rework` counts the
      cards rejected in the window and not yet accepted;
    * `areas` — the same per area: the handbook page whose `covers:` take in
      most of a card's paths, or `unmapped` for a card with no paths, no
      page covering them, or no handbook. Most rejections first;
    * `jobs` — the runner jobs that finished in the window, and of them the
      timeouts, failures, requeues (`recovery` requeued) and give-ups, each
      `per_100` jobs;
    * `health` — the health incidents raised in the window: `fixed` by the
      monitor, `flagged` to a person (at any point), `cleared` by
      themselves and still `open`;
    * `rejections` (#1798) — the verifiers' rejections in the window, in
      parts: `by_part` (the ask, the bar, the rules, the suite, the Handbook
      line, a surviving mutant (#2354): how many rejections failed each), `by_rule` (each rule id broken,
      with its page and severity from the handbook, most broken first),
      `disputed_lines` (rejections that disputed the `Handbook:` line) and
      `unparted`, the rejections that name no part;
    * `audits` — the audits of accepted cards decided in the window, and how
      many `agreed` and `disagreed`;
    * `cold_read` (#4953) — the verifiers' cold reads (#4952): of the
      verdicts decided in the window (each `**Accepted** by` and
      `**Rejected** by` comment), how many graded the change `A`, `B`, `C`
      or `D` (its `Checks:` block's `cold read: grade X` line) and how many
      carry `none`, with `previous`, the same for the window before. It
      only reports: no grade holds or fails a card.

  A card keeps only its last verdict (`verify_checks`), so each decision is
  read from the comment `Slipdock.Verified.decide/5` posts for it: a
  `**Rejected** by` comment's `Checks:` lines are its parts. One without
  them, made since verdicts were kept in parts (migration
  `#{@parts_migration}`, as this database ran it), has the parts its reason
  cites (`Checks.from_reason/1`, what the verdict stored); one from before
  that is unparted.

  `previous` holds the window before's `verified` numbers, for a trend.
  """

  import Ecto.Query

  alias Slipdock.Boards.{Activity, Board, Card}
  alias Slipdock.Health.Incident
  alias Slipdock.Repo
  alias Slipdock.Runners.Job

  @default_days 30
  @max_days 365
  @accepted ~w(accepted merging)

  @doc "The window a report looks back over unless asked: #{@default_days} days."
  def default_days, do: @default_days

  @doc """
  The report for `board` and the boards beneath it. Options: `:days`
  (1–#{@max_days}, as an integer or a string; #{@default_days} otherwise) and `:now`.
  """
  def for_board(%Board{} = board, opts \\ []) do
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)
    days = opts |> Keyword.get(:days) |> clamp_days()
    since = DateTime.add(now, -days * 86_400, :second)
    prev_since = DateTime.add(since, -days * 86_400, :second)
    ids = tree_ids(board)
    accepted = accepted_cards(ids, prev_since, now)
    reopened = reopened_ids(Enum.map(accepted, & &1.id))

    {current, previous} =
      Enum.split_with(accepted, &(DateTime.compare(&1.verify_at, since) != :lt))

    %{
      days: days,
      since: DateTime.truncate(since, :second),
      until: DateTime.truncate(now, :second),
      verified: Map.put(verified(current, reopened), :in_rework, in_rework(ids, since, now)),
      areas: areas(board, current, reopened),
      jobs: jobs(ids, since, now),
      health: health(board, ids, since, now),
      rejections: rejections(board, ids, since, now),
      audits: audits(ids, since, now),
      cold_read: cold_read(ids, prev_since, since, now),
      review: review(board, ids, {prev_since, since, now}, days),
      previous: verified(previous, reopened)
    }
  end

  # -- Verified cards --------------------------------------------------------------

  defp accepted_cards(ids, from, to) do
    Repo.all(
      from c in Card,
        where:
          c.board_id in ^ids and c.verify_state in @accepted and c.verify_at >= ^from and
            c.verify_at <= ^to and is_nil(c.stand_in_for_id),
        select: %{
          id: c.id,
          paths: c.paths,
          rejections: c.verify_rejections,
          verify_at: c.verify_at
        }
    )
  end

  # The cards a person reopened, ever: the activity log says so.
  defp reopened_ids([]), do: MapSet.new()

  defp reopened_ids(card_ids) do
    Repo.all(
      from a in Activity,
        where: a.card_id in ^card_ids and like(a.message, "reopened “%"),
        distinct: true,
        select: a.card_id
    )
    |> MapSet.new()
  end

  defp in_rework(ids, from, to) do
    Repo.aggregate(
      from(c in Card,
        where:
          c.board_id in ^ids and c.verify_state == "rejected" and c.verify_at >= ^from and
            c.verify_at <= ^to and is_nil(c.archived_at)
      ),
      :count
    )
  end

  defp verified(cards, reopened) do
    accepted = length(cards)
    rejections = Enum.sum_by(cards, &(&1.rejections || 0))
    ftr = Enum.count(cards, &first_time_right?(&1, reopened))

    %{
      accepted: accepted,
      first_time_right: ftr,
      rate: rate(ftr, accepted),
      rejections: rejections,
      per_card: ratio(rejections, accepted),
      reopened: Enum.count(cards, &MapSet.member?(reopened, &1.id))
    }
  end

  defp first_time_right?(card, reopened),
    do: (card.rejections || 0) == 0 and not MapSet.member?(reopened, card.id)

  # Each accepted card in its area: the handbook page covering most of its
  # paths, or unmapped.
  defp areas(board, cards, reopened) do
    handbook = Slipdock.Handbook.find(board)
    areas = area_each(handbook, cards)

    cards
    |> Enum.zip(areas)
    |> Enum.group_by(fn {_card, area} -> area end, fn {card, _area} -> card end)
    |> Enum.map(fn {area, cards} ->
      v = verified(cards, reopened)

      Map.merge(area, %{
        cards: v.accepted,
        first_time_right: v.first_time_right,
        rate: v.rate,
        rejections: v.rejections,
        per_card: v.per_card
      })
    end)
    |> Enum.sort_by(&{-&1.rejections, -&1.cards, &1.code == nil, &1.title})
  end

  @unmapped %{code: nil, title: "unmapped"}

  # Each card's area, in order. The handbook matches every distinct path
  # once for all the cards (#1977).
  defp area_each(nil, cards), do: Enum.map(cards, fn _ -> @unmapped end)

  defp area_each(handbook, cards) do
    handbook
    |> Slipdock.Handbook.pages_for_each(Enum.map(cards, &(&1.paths || [])))
    |> Enum.map(fn
      [%{code: code, title: title} | _] -> %{code: code, title: title}
      [] -> @unmapped
    end)
  end

  # -- Jobs ------------------------------------------------------------------------

  defp jobs(ids, from, to) do
    rows =
      Repo.all(
        from j in Job,
          where: j.board_id in ^ids and j.finished_at >= ^from and j.finished_at <= ^to,
          select: {j.status, j.recovery}
      )

    total = length(rows)

    counts = %{
      timeouts: Enum.count(rows, &(elem(&1, 0) == "timeout")),
      failed: Enum.count(rows, &(elem(&1, 0) == "failed")),
      requeues:
        Enum.count(rows, &Enum.member?(["requeued", "requeued_before_done"], elem(&1, 1))),
      gave_up: Enum.count(rows, &(elem(&1, 1) == "gave_up"))
    }

    Map.merge(counts, %{
      jobs: total,
      per_100: Map.new(counts, fn {k, n} -> {k, per_100(n, total)} end)
    })
  end

  # -- Health ------------------------------------------------------------------------

  # A root board's incidents are filed on it; a sub-board's are the ones
  # about its cards.
  defp health(board, ids, from, to) do
    card_ids = from(c in Card, where: c.board_id in ^ids, select: c.id)

    rows =
      Repo.all(
        from i in Incident,
          where:
            (i.board_id == ^board.id or i.card_id in subquery(card_ids)) and
              i.inserted_at >= ^from and i.inserted_at <= ^to,
          select: {i.status, i.flagged_at}
      )

    %{
      incidents: length(rows),
      fixed: Enum.count(rows, &(elem(&1, 0) == "fixed")),
      flagged: Enum.count(rows, &(elem(&1, 1) != nil or elem(&1, 0) == "flagged")),
      cleared: Enum.count(rows, &(elem(&1, 0) == "cleared")),
      open: Enum.count(rows, &(elem(&1, 0) == "open"))
    }
  end

  # -- Rejections in parts ------------------------------------------------------

  @part_order ~w(ask bar rules suite handbook_line mutants)

  defp rejections(board, ids, from, to) do
    since_parts = parts_since()

    decisions =
      for {body, at} <- decision_comments(ids, "**Rejected** by%", from, to),
          do: rejection_parts(body, at, since_parts)

    rules = handbook_rules(board)
    count = fn kind -> Enum.count(decisions, &Enum.any?(&1, fn p -> elem(p, 0) == kind end)) end

    %{
      rejections: length(decisions),
      unparted: Enum.count(decisions, &(&1 == [])),
      by_part:
        for(kind <- @part_order, (n = count.(kind)) > 0, do: %{part: kind, count: n})
        |> Enum.sort_by(&(-&1.count)),
      by_rule: by_rule(decisions, rules),
      disputed_lines: count.("handbook_line")
    }
  end

  defp by_rule(decisions, rules) do
    known = Map.new(rules, &{String.upcase(&1.id), &1})

    decisions
    |> Enum.flat_map(fn parts -> for {"rules", id} <- parts, do: id end)
    |> Enum.frequencies()
    |> Enum.map(fn {id, n} ->
      rule = known[id]

      %{
        id: id,
        count: n,
        severity: rule && rule.severity,
        page: rule && %{code: rule.page, title: rule.page_title}
      }
    end)
    |> Enum.sort_by(&{-&1.count, &1.id})
  end

  @doc """
  When each rule was last cited by a verifier's rejection on the boards
  `ids` (#4956): `%{"UX-4" => DateTime}`, read from the `**Rejected** by`
  comments as `by_rule` counts them (`rejection_parts/3`), over all their
  history. The gardener's `idle_rule` check reads it.
  """
  def rule_citations(ids, now \\ DateTime.utc_now()) when is_list(ids) do
    since_parts = parts_since()

    for {body, at} <- decision_comments(ids, "**Rejected** by%", ~U[1970-01-01 00:00:00Z], now),
        {"rules", id} <- rejection_parts(body, at, since_parts),
        reduce: %{} do
      acc -> Map.update(acc, id, at, &latest(&1, at))
    end
  end

  defp latest(a, b), do: if(DateTime.compare(a, b) == :lt, do: b, else: a)

  defp handbook_rules(board) do
    case Slipdock.Handbook.find(board) do
      nil -> []
      handbook -> Slipdock.Handbook.Rules.rules(handbook)
    end
  end

  defp audits(ids, from, to) do
    bodies = decision_comments(ids, "**Audit: %", from, to)

    agreed =
      Enum.count(bodies, fn {body, _} -> String.starts_with?(body, "**Audit: agrees**") end)

    disagreed =
      Enum.count(bodies, fn {body, _} -> String.starts_with?(body, "**Audit: disagrees**") end)

    %{audits: agreed + disagreed, agreed: agreed, disagreed: disagreed}
  end

  # -- Cold reads ---------------------------------------------------------------

  # Every verdict from `from` to `to`, by its cold read's grade (#4953):
  # those from `since` on are the window, the ones before it `previous`.
  defp cold_read(ids, from, since, to) do
    {current, previous} =
      (decision_comments(ids, "**Accepted** by%", from, to) ++
         decision_comments(ids, "**Rejected** by%", from, to))
      |> Enum.split_with(fn {_, at} -> DateTime.compare(at, since) != :lt end)

    Map.put(grade_mix(current), :previous, grade_mix(previous))
  end

  defp grade_mix(decisions) do
    grades = Enum.frequencies_by(decisions, fn {body, _} -> cold_read_grade(body) end)
    n = &Map.get(grades, &1, 0)
    %{A: n.("A"), B: n.("B"), C: n.("C"), D: n.("D"), none: n.(nil), verdicts: length(decisions)}
  end

  @doc """
  The cold read's grade a decision comment carries (#4953): its `Checks:`
  block's `- cold read: grade B` line, `"A"` to `"D"`; nil without one.
  """
  def cold_read_grade(body) when is_binary(body) do
    with [_, lines] <- String.split(body, "\n\nChecks:\n", parts: 2),
         [_, grade] <- Regex.run(~r/^\s*-\s+cold read:\s+grade\s+([A-D])\b/mu, lines) do
      grade
    else
      _ -> nil
    end
  end

  defp decision_comments(ids, pattern, from, to) do
    Repo.all(
      from cm in Slipdock.Boards.Comment,
        join: c in Card,
        on: c.id == cm.card_id,
        where:
          c.board_id in ^ids and like(cm.body, ^pattern) and cm.inserted_at >= ^from and
            cm.inserted_at <= ^to,
        order_by: [asc: cm.id],
        select: {cm.body, cm.inserted_at}
    )
  end

  # When this database began keeping verdicts in parts; nil if it never ran
  # the migration (then no rejection is held to be from before it).
  defp parts_since do
    case Repo.query!("SELECT inserted_at FROM schema_migrations WHERE version = $1", [
           @parts_migration
         ]).rows do
      [[%NaiveDateTime{} = at]] -> DateTime.from_naive!(at, "Etc/UTC")
      _ -> nil
    end
  end

  @doc """
  The failing parts of one rejection, from the comment it was posted as
  (`body`, at `at`): `[{"bar", "2"}, {"rules", "UX-4"}, {"ask", nil}, …]`,
  `[]` when it names none. `since_parts` is when verdicts began to be kept
  in parts: a comment from before it, without a `Checks:` block, is
  unparted whatever its reason says.
  """
  def rejection_parts(body, at, since_parts) when is_binary(body) do
    case String.split(body, "\n\nChecks:\n", parts: 2) do
      [_, lines] ->
        lines |> String.split("\n") |> Enum.flat_map(&checks_line/1) |> Enum.uniq()

      [_] ->
        if since_parts && DateTime.compare(at, since_parts) == :lt,
          do: [],
          else: body |> reason() |> Slipdock.Verified.Checks.from_reason() |> map_parts()
    end
  end

  # The reason: what follows the comment's opening line.
  defp reason(body), do: body |> String.split("\n\n", parts: 2) |> Enum.at(1, "")

  # One `- label: result[ — why]` line, as `Checks.lines/1` wrote it.
  defp checks_line(line) do
    case Regex.run(~r/^\s*-\s+(.+?):\s+(.+?)(?:\s+—\s.*)?\s*$/u, line) do
      [_, label, result] -> line_part(label, result)
      _ -> []
    end
  end

  defp line_part("the ask", "misses"), do: [{"ask", nil}]
  defp line_part("Handbook line", "disputed"), do: [{"handbook_line", nil}]

  defp line_part("suite", result) do
    if Slipdock.Verified.Checks.failing_result?(result), do: [{"suite", nil}], else: []
  end

  defp line_part("bar " <> item, "fail"), do: [{"bar", String.trim(item)}]
  defp line_part("mutant", "survived"), do: [{"mutants", nil}]
  defp line_part("live " <> _service, "fail"), do: [{"live", nil}]

  defp line_part(label, "broken") do
    case Regex.run(~r/^([A-Z][A-Z0-9]*-[0-9]+)\b/iu, label) do
      [_, id] -> [{"rules", String.upcase(id)}]
      _ -> []
    end
  end

  defp line_part(_label, _result), do: []

  # A stored verdict's failing parts, in the same shape.
  defp map_parts(checks) do
    ask = if checks["ask"] == "misses", do: [{"ask", nil}], else: []
    line = if checks["handbook_line"] == "disputed", do: [{"handbook_line", nil}], else: []
    bar = for %{"result" => "fail", "item" => i} <- checks["bar"] || [], do: {"bar", i}
    rules = for %{"result" => "broken", "id" => id} <- checks["rules"] || [], do: {"rules", id}
    ask ++ bar ++ rules ++ line
  end

  # -- Review: merged without a person, and the person's load (#4955) ----------

  defp review(%Board{profiles: true}, ids, {from, since, to}, days) do
    merged = merged_cards(ids, from, to)
    looked = looked_at(Enum.map(merged, & &1.id))

    {merged_now, merged_before} =
      Enum.split_with(merged, &(DateTime.compare(&1.at, since) != :lt))

    {decided_now, decided_before} = decisions(ids, from, since, to)

    Map.merge(review_window(merged_now, looked, decided_now, days), %{
      previous: review_window(merged_before, looked, decided_before, days)
    })
  end

  defp review(_board, _ids, _window, _days), do: nil

  defp review_window(merged, looked, decided, days) do
    %{
      merged: look_split(merged, looked),
      by_profile:
        merged
        |> Enum.group_by(&(&1.profile || "unprofiled"))
        |> Enum.map(fn {profile, cards} ->
          Map.put(look_split(cards, looked), :profile, profile)
        end)
        |> Enum.sort_by(&{profile_rank(&1.profile), &1.profile}),
      decisions: Map.put(decided, :per_day, Float.round(decided.total / days, 2))
    }
  end

  defp profile_rank(profile),
    do: Enum.find_index(Slipdock.Profiles.names(), &(&1 == profile)) || 99

  defp look_split(cards, looked) do
    after_look = Enum.count(cards, &after_look?(&1, looked))
    total = length(cards)

    %{
      merged: total,
      no_look: total - after_look,
      after_look: after_look,
      no_look_share: rate(total - after_look, total)
    }
  end

  # A person looked before it merged: they merged it by hand, accepted it
  # themselves, or approved a held card's merge.
  defp after_look?(card, looked),
    do: card.by_hand or person_actor?(card.verify_by) or MapSet.member?(looked, card.id)

  defp person_actor?(%{} = by), do: (by["kind"] || by[:kind]) |> to_string() == "human"
  defp person_actor?(_by), do: false

  # The cards merged from `from` to `to`, as the ledger counts them: a merge
  # job finished done, or (a person's "merged it myself") a completed card
  # with a merge sha and no merge job done. Each card once, at its last merge.
  defp merged_cards(ids, from, to) do
    kind = Slipdock.Verified.merge_kind()

    (merge_jobs_done(ids, from, to, kind) ++ merged_by_hand(ids, from, to, kind))
    |> Enum.map(&%{&1 | at: to_utc(&1.at)})
    |> Enum.group_by(& &1.id)
    |> Enum.map(fn {_id, rows} -> Enum.max_by(rows, & &1.at, DateTime) end)
  end

  defp merge_jobs_done(ids, from, to, kind) do
    Repo.all(
      from j in Job,
        join: c in Card,
        on: c.id == j.card_id,
        where:
          c.board_id in ^ids and j.kind == ^kind and j.status == "done" and
            j.finished_at >= ^from and j.finished_at <= ^to and is_nil(c.stand_in_for_id),
        select: %{
          id: c.id,
          at: j.finished_at,
          profile: c.profile,
          verify_by: c.verify_by,
          by_hand: false
        }
    )
  end

  defp merged_by_hand(ids, from, to, kind) do
    Repo.all(
      from c in Card,
        as: :card,
        where:
          c.board_id in ^ids and not is_nil(c.merge_sha) and c.completed and
            c.completed_at >= ^from and c.completed_at <= ^to and is_nil(c.stand_in_for_id) and
            not exists(
              from j in Job,
                where: j.card_id == parent_as(:card).id and j.kind == ^kind and j.status == "done"
            ),
        select: %{
          id: c.id,
          at: c.completed_at,
          profile: c.profile,
          verify_by: c.verify_by,
          by_hand: true
        }
    )
  end

  # The cards a person approved the merge of, once held (#1952, #3519).
  defp looked_at([]), do: MapSet.new()

  defp looked_at(card_ids) do
    Repo.all(
      from cm in Slipdock.Boards.Comment,
        where: cm.card_id in ^card_ids and like(cm.body, "**Merge approved** by%"),
        distinct: true,
        select: cm.card_id
    )
    |> MapSet.new()
  end

  # What people decided from `from` to `to`, split at `since`: each window's
  # waits answered, held cards decided and verdicts.
  defp decisions(ids, from, since, to) do
    held = Slipdock.Verified.held_purpose()

    waits =
      Repo.all(
        from w in Slipdock.Boards.Wait,
          join: c in Card,
          on: c.id == w.card_id,
          where:
            c.board_id in ^ids and w.close_reason == "answered" and not is_nil(w.closed_by_id) and
              w.closed_at >= ^from and w.closed_at <= ^to and
              (is_nil(w.purpose) or w.purpose != ^held),
          select: w.closed_at
      )
      |> Enum.map(&{:waits_answered, to_utc(&1)})

    verdicts =
      (decision_comments(ids, "**Merge approved** by%", from, to) ++
         decision_comments(ids, "**Accepted** by%", from, to) ++
         decision_comments(ids, "**Rejected** by%", from, to))
      |> Enum.flat_map(fn {body, at} ->
        case person_decision(body) do
          nil -> []
          kind -> [{kind, to_utc(at)}]
        end
      end)

    {now, before} =
      Enum.split_with(waits ++ verdicts, &(DateTime.compare(elem(&1, 1), since) != :lt))

    {decision_counts(now), decision_counts(before)}
  end

  defp decision_counts(rows) do
    n = Enum.frequencies_by(rows, &elem(&1, 0))

    counts = %{
      waits_answered: Map.get(n, :waits_answered, 0),
      held_decided: Map.get(n, :held_decided, 0),
      verdicts: Map.get(n, :verdicts, 0)
    }

    Map.put(counts, :total, counts.waits_answered + counts.held_decided + counts.verdicts)
  end

  @doc """
  What a decision comment counts as in the person's review load (#4955):
  `:held_decided` for a person's merge approval or send-back of a held
  card, `:verdicts` for a person's acceptance or rejection, nil for one an
  agent, a runner or the server made (`Verified.Actors` names them so).
  """
  def person_decision(body) when is_binary(body) do
    case Regex.run(~r/^\*\*(Accepted|Rejected|Merge approved)\*\* by (.*)$/mu, body) do
      [_, verdict, who] ->
        cond do
          not person_name?(who) -> nil
          verdict == "Merge approved" -> :held_decided
          String.contains?(body, "\n\nSent back before merging: ") -> :held_decided
          true -> :verdicts
        end

      _ ->
        nil
    end
  end

  @not_people ["runner ", "agent “", "an agent", "the server"]

  defp person_name?(who), do: not String.starts_with?(who, @not_people)

  defp to_utc(%DateTime{} = at), do: at
  defp to_utc(%NaiveDateTime{} = at), do: DateTime.from_naive!(at, "Etc/UTC")

  # -- Words -------------------------------------------------------------------------

  @doc """
  The report as one line: first-time-right, rejections per card, and the
  job outcomes when there were jobs.
  """
  def sentence(%{verified: v, jobs: j, days: days} = r) do
    verified =
      if v.accepted == 0,
        do: "no cards accepted",
        else:
          "#{pct(v.rate)} right first time (#{v.first_time_right} of #{v.accepted})" <>
            trend(v.rate, r.previous.rate) <> " · #{v.per_card} rejections per card"

    jobs =
      if j.jobs == 0,
        do: [],
        else: [
          "#{j.jobs} jobs: #{j.per_100.timeouts} timeouts, #{j.per_100.requeues} requeues " <>
            "and #{j.per_100.gave_up} give-ups per 100"
        ]

    Enum.join(["#{days}d: " <> verified | jobs], " · ")
  end

  defp trend(_now, nil), do: ""
  defp trend(nil, _before), do: ""
  defp trend(same, same), do: ""
  defp trend(now, before) when now > before, do: " ↑"
  defp trend(_now, _before), do: " ↓"

  @doc "A share as a whole percentage, or – when there is none."
  def pct(nil), do: "–"
  def pct(r), do: "#{round(r * 100)}%"

  # -- Bits --------------------------------------------------------------------------

  @doc "The ids of `board` and every board beneath it, however deep."
  def tree_ids(%Board{id: id}), do: tree_ids([id], [id])

  defp tree_ids([], acc), do: acc

  defp tree_ids(frontier, acc) do
    next =
      Repo.all(
        from b in Board,
          join: c in Card,
          on: b.parent_card_id == c.id,
          where: c.board_id in ^frontier and b.id not in ^acc,
          select: b.id
      )

    tree_ids(next, acc ++ next)
  end

  defp rate(_n, 0), do: nil
  defp rate(n, total), do: Float.round(n / total, 3)

  defp ratio(_n, 0), do: nil
  defp ratio(n, total), do: Float.round(n / total, 2)

  defp per_100(_n, 0), do: nil
  defp per_100(n, total), do: Float.round(n * 100 / total, 1)

  defp clamp_days(nil), do: @default_days

  defp clamp_days(d) when is_binary(d) do
    case Integer.parse(d) do
      {n, ""} -> clamp_days(n)
      _ -> @default_days
    end
  end

  defp clamp_days(d) when is_integer(d), do: d |> max(1) |> min(@max_days)
  defp clamp_days(_), do: @default_days
end

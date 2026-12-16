defmodule Slipdock.Runners.Backpressure do
  @moduledoc """
  Backpressure (#4947, W-3963): automated work waits when people can't keep
  up with it.

  **The review limit** is a tree setting, the root board's `review_limit`
  (0, the default, is off). While the tree has that many items or more
  waiting on a person (`waiting_on_people/1`), new automated work waits:
  a `list_top` rule sends no card, and a runner is handed no job, for a
  card not already in progress. Jobs that verify, merge or audit (an audit
  is a verify job), the overseer's passes, release jobs and jobs with no
  card are never held, nor is work already in progress. Held work says
  why, where *WIP full* is said (`Slipdock.Runners.held_reason/2`), with
  `line/1`. Nothing is stored: every check counts again, so the hold
  clears by itself once the count drops below the limit.

  **The rejection trip** (#4948) is a pause, not a hold: the root board's
  `rejection_trip` of its last `rejection_window` verify verdicts (*Pause
  runners when N of the last M verdicts are rejections*; a trip of 0, the
  default, is off, and the window 10). After each rejection
  (`Slipdock.Verified.decide/5`), `after_rejection/1` reads the tree's
  verdicts newest first, each `**Accepted** by` and `**Rejected** by`
  comment as `Slipdock.Quality` reads them, counting only those since the
  last time a person resumed a pause on the tree, so a resume starts the
  count afresh. When N of them are rejections it pauses the pool that built
  the rejected card (its newest build job's; the whole tree when no runner
  built it) with `Slipdock.Runners.pause/4`, as the tripwire does: actor
  `threshold`, reason *6 of the last 10 verdicts were rejections*. The
  pause shows the banner; an urgent alert goes on the root board and an
  email to its owner. As with every pause, only a person resumes it.

  The settings live on the root (`Slipdock.Boards.Board.tree_settings/0`).
  """

  import Ecto.Query

  alias Slipdock.Boards.{Board, Card, Comment, Wait}
  alias Slipdock.{Attention, CardState, Repo, Runners}
  alias Slipdock.Runners.{Job, Pause}

  @doc "The tree's review limit, read from its root: 0 when off."
  def review_limit(%Board{root_id: nil, review_limit: limit}), do: limit || 0
  def review_limit(%Board{root_id: root_id}), do: review_limit(root_id)

  def review_limit(root_id) when is_integer(root_id) do
    Repo.one(from(b in Board, where: b.id == ^root_id, select: b.review_limit)) || 0
  end

  @doc """
  How many of the tree's items wait on a person, as *Waiting on you*
  counts them for anyone on the tree, each card once: a live card (open,
  not archived, not a stand-in) with an open wait, held for a person to
  merge (`verify_state` `held`), or flagged `review` where the flag's
  attention is `person` (`Slipdock.Attention`: not one a verifier agent
  or the merge runner will clear). The overseer's own conditions are not
  counted.
  """
  def waiting_on_people(root_id) do
    open_waits = from(w in Wait, where: is_nil(w.closed_at), select: w.card_id)

    from(c in Card,
      join: b in Board,
      on: b.id == c.board_id,
      where: b.id == ^root_id or b.root_id == ^root_id,
      where: is_nil(c.archived_at) and not c.completed and is_nil(c.stand_in_for_id),
      where:
        c.id in subquery(open_waits) or c.verify_state == "held" or
          fragment("'review' = ANY(?)", c.flags),
      select: {c.id, c.id in subquery(open_waits), c.verify_state, c.flags, b}
    )
    |> Repo.all()
    |> Enum.count(&on_a_person?/1)
  end

  defp on_a_person?({_id, true, _state, _flags, _board}), do: true
  defp on_a_person?({_id, _waited, "held", _flags, _board}), do: true

  defp on_a_person?({_id, _waited, state, flags, board}) do
    card = %{flags: flags, verify_state: state, state: %{verifier: CardState.verifier?(board)}}
    Enum.member?(flags || [], "review") and Attention.person?("review", card)
  end

  @doc """
  `{count, limit}` while the tree under `root_id` is at or over its review
  limit, else nil (always nil with the limit off).
  """
  def review_full(root_id) do
    case review_limit(root_id) do
      limit when is_integer(limit) and limit > 0 ->
        count = waiting_on_people(root_id)
        if count >= limit, do: {count, limit}

      _off ->
        nil
    end
  end

  @doc ~S'The held line: `"Review queue full: 12 waiting on a person (limit 10)"`.'
  def line({count, limit}),
    do: "Review queue full: #{count} waiting on a person (limit #{limit})"

  @doc """
  The held line when the review limit holds new work for `card`: its tree
  is full and the card isn't in progress already (it is the work, not more
  of it). Else nil.
  """
  def card_held(%Card{} = card) do
    card = Repo.preload(card, :column)

    with false <- Slipdock.Flow.doing_list?(card.column),
         {_count, _limit} = full <- review_full(Slipdock.Boards.root_of_board(card.board_id)) do
      line(full)
    else
      _ -> nil
    end
  end

  ## The rejection trip (#4948) ------------------------------------------------

  @threshold %{kind: "agent", agent: "threshold", via: "server", user_id: nil, job_id: nil}

  @doc """
  The tree's rejection trip, `{n, m}`: pause when `n` of the last `m`
  verdicts are rejections, `n` 0 when off. Read from `board`'s root.
  """
  def rejection_trip(%Board{root_id: nil} = root),
    do: {root.rejection_trip, root.rejection_window}

  def rejection_trip(%Board{root_id: root_id}), do: rejection_trip(Repo.get!(Board, root_id))

  @doc """
  After a verify verdict rejected `card`: pauses the pool that built it
  when its tree's rejection trip is on, nothing holds that pool already,
  and N of the tree's last M verdicts since the last resume are
  rejections; then raises the alert and emails the root's owner. Answers
  `{:tripped, pause}`, or `:quiet`.
  """
  def after_rejection(%Card{} = card) do
    root = Repo.get!(Board, Slipdock.Boards.root_of_board(card.board_id))
    pool = built_by(card)

    with {trip, window} when trip > 0 <- rejection_trip(root),
         nil <- Runners.pause_for(root.id, pool),
         verdicts = verdicts(root.id, last_resume(root.id), window),
         rejected when rejected >= trip <- Enum.count(verdicts, & &1),
         reason = trip_reason(rejected, length(verdicts)),
         {:ok, pause} <-
           Runners.pause(root, %{"pool" => pool, "reason" => reason}, nil, @threshold) do
      tell(root, card, pause, {trip, window})
      {:tripped, pause}
    else
      _ -> :quiet
    end
  end

  @doc "The pause's reason, as `6 of the last 10 verdicts were rejections`."
  def trip_reason(rejected, verdicts),
    do: "#{rejected} of the last #{verdicts} verdicts were rejections"

  # The pool of the card's newest build job; nil (the whole tree) when no
  # runner built it.
  defp built_by(%Card{id: id}) do
    from(j in Job,
      where: j.card_id == ^id and j.kind not in ^Runners.wip_exempt_kinds(),
      order_by: [desc: j.id],
      limit: 1,
      select: j.pool
    )
    |> Repo.one()
  end

  # When a person last resumed a pause on the tree, any scope; nil if never.
  defp last_resume(root_id) do
    Repo.one(
      from(p in Pause,
        where: p.root_board_id == ^root_id,
        # An open pause's is null, which max leaves out.
        select: max(p.resumed_at)
      )
    )
  end

  # The tree's last `window` verdicts from `since` on, newest first: true
  # for a rejection, false for an acceptance.
  defp verdicts(root_id, since, window) do
    from(cm in Comment,
      join: c in Card,
      on: c.id == cm.card_id,
      join: b in Board,
      on: b.id == c.board_id,
      where: b.id == ^root_id or b.root_id == ^root_id,
      where: like(cm.body, "**Accepted** by%") or like(cm.body, "**Rejected** by%"),
      order_by: [desc: cm.inserted_at, desc: cm.id],
      limit: ^window,
      select: like(cm.body, "**Rejected** by%")
    )
    |> since(since)
    |> Repo.all()
  end

  defp since(query, nil), do: query
  defp since(query, at), do: where(query, [cm], cm.inserted_at >= ^at)

  defp tell(root, card, pause, {trip, window}) do
    title = String.slice("Runners paused: #{pause.reason}", 0, 200)

    body =
      Enum.join(
        [
          "#{String.capitalize(Pause.scope(pause))} on #{root.name} is paused by its rejection trip (#{trip} of the last #{window} verdicts): #{pause.reason}.",
          "The last was card ##{card.id}, “#{card.title}”.",
          "Read what the verifiers rejected before a person resumes it; resuming starts the count afresh."
        ],
        " "
      )

    Slipdock.Automations.raise_alert(%{
      "board_id" => root.id,
      "card_id" => card.id,
      "severity" => "urgent",
      "title" => title,
      "body" => String.slice(body, 0, 1000)
    })

    owner = root.owner_id && Repo.get(Slipdock.Accounts.User, root.owner_id)

    if owner do
      Slipdock.Deferred.defer(fn ->
        Slipdock.Automations.Notifier.deliver([owner.email], title, body, card: card)
      end)
    end

    :ok
  end
end

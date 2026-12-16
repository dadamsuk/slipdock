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

  The settings live on the root (`Slipdock.Boards.Board.tree_settings/0`);
  a later one (the rejection trip) goes beside `review_limit` here.
  """

  import Ecto.Query

  alias Slipdock.Boards.{Board, Card, Wait}
  alias Slipdock.{Attention, CardState, Repo}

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
end

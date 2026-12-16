defmodule Slipdock.Overseer.Checks.MergeConflicts do
  @moduledoc """
  Merge conflicts (#4949, W-3963): over the last `window_days/0` days on the
  tree, more than `max_percent/0`% of the merge jobs that ended ended in a
  conflict (`Slipdock.Verified.Merging.conflict?/1`), with at least
  `min_jobs/0` of them, so a handful of merges can't trip it. W-2738 turned
  lanes off and named this rate as the trigger to revisit that; the check
  watches it so nobody has to rerun the numbers.

  One condition for the tree, naming the rate, the cards whose merges
  conflicted and W-2738. It clears when the rate falls to the limit or
  below, or the merges in the window fall under the minimum. It only flags.

  A merge job counts once it has ended `done`, `failed` or `timeout`, by
  when it ended; a cancelled or parked one is somebody's choice, not a
  merge's outcome.
  """
  @behaviour Slipdock.Overseer.Check

  import Ecto.Query

  alias Slipdock.Boards.Card
  alias Slipdock.Overseer.Check
  alias Slipdock.Repo
  alias Slipdock.Runners.Job
  alias Slipdock.Verified.Merging

  @window_days 14
  @min_jobs 20
  @max_percent 5
  @ended ~w(done failed timeout)

  @doc "Days of merge jobs the rate is taken over."
  def window_days, do: @window_days

  @doc "The fewest merge jobs in the window for the rate to count."
  def min_jobs, do: @min_jobs

  @doc "The percentage of conflicts the rate must be over to fire."
  def max_percent, do: @max_percent

  @impl true
  def key, do: "merge_conflicts"

  @impl true
  def label, do: "Merge conflicts"

  @impl true
  def find(ctx) do
    jobs = merge_jobs(ctx)
    total = length(jobs)
    conflicts = Enum.filter(jobs, &Merging.conflict?/1)
    n = length(conflicts)

    if total >= @min_jobs and n * 100 > @max_percent * total do
      [condition(conflicts, n, total)]
    else
      []
    end
  end

  defp condition(conflicts, n, total) do
    cards = conflicts |> Enum.map(& &1.card) |> Enum.uniq_by(& &1.id)
    rate = percent(n, total)

    %{
      subject: "tree",
      card_id: hd(cards).id,
      title:
        "Merge conflicts at #{rate}: #{n} of #{total} merges in #{@window_days} days " <>
          "(over #{@max_percent}%)",
      why:
        "#{n} of the #{total} merge jobs that ended on the board in the last " <>
          "#{@window_days} days ended in a conflict (#{rate}, over the #{@max_percent}% " <>
          "W-2738 set as the trigger to revisit lanes): " <> Check.refs(cards) <> ".",
      todo:
        "See what the conflicting cards share (sibling subcards editing the same files, " <>
          "say) and decide on W-2738 whether lanes come back or the cards are split " <>
          "differently. This clears when the rate falls to #{@max_percent}% or below."
    }
  end

  # Newest first, so the condition's card is the latest to conflict.
  defp merge_jobs(%{board_ids: ids, now: now}) do
    since = DateTime.add(now, -@window_days * 86_400, :second)

    from(j in Job,
      join: c in Card,
      on: c.id == j.card_id,
      where: j.board_id in ^ids and j.kind == ^Merging.merge_kind(),
      where: j.status in @ended,
      where: j.finished_at >= ^since,
      order_by: [desc: j.finished_at, desc: j.id],
      select: %{
        status: j.status,
        output: j.output,
        log_tail: j.log_tail,
        card: %{id: c.id, title: c.title}
      }
    )
    |> Repo.all()
  end

  defp percent(n, total) do
    tenths = round(n * 1000 / total)
    "#{div(tenths, 10)}.#{rem(tenths, 10)}%"
  end
end

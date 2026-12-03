defmodule Slipdock.Wiki.Conversations.Extraction do
  @moduledoc """
  The extraction job a capture queues (#4379, W-3274 part 3): each capture
  page that is new or whose text changed queues one job in the `memory`
  runner pool on the Knowledge Base, of kind `memory`, whose prompt is the
  page's code and nothing else. A runner of that pool claims it like any
  job (`claim_job`, or a machine's runner whose agent is `memory`); what it
  runs is the machine's own config, never the server's.

  A capture that arrives while the page's job is still queued queues
  nothing more: that job hasn't been taken, and will read the page as it
  is when it is. Once it has been claimed, the next change queues a new
  one. Captures of one session are already one at a time
  (`Slipdock.Wiki.Conversations.capture/4`), so the look-up and the insert
  can't race.

  A queued job whose page has gone, or been archived, is withdrawn before
  the pool's next claim (`withdraw_gone/1`): there is nothing left to read.
  """

  import Ecto.Query, warn: false

  alias Slipdock.Boards.Board
  alias Slipdock.Repo
  alias Slipdock.Runners
  alias Slipdock.Runners.{Job, Runner}
  alias Slipdock.Wiki.Page

  require Logger

  @pool "memory"
  @kind "memory"

  @doc "The runner pool extraction jobs go to."
  def pool, do: @pool

  @doc "The kind of an extraction job: a machine's runner whose agent is `memory` takes it."
  def kind, do: @kind

  @doc """
  Queues the extraction of capture page `page` on `board` (the Knowledge
  Base): the job, the one still waiting for it, or nil when the queue held
  it back (a full queue, the per-minute allowance), which leaves the
  capture itself as it was.
  """
  def queue(%Board{} = board, %Page{code: code}) when is_binary(code) do
    case Runners.queue_data(board, @pool, @kind, code) do
      {:ok, %Job{} = job} ->
        job

      {:ok, :already_queued, job} ->
        job

      {:error, reason} ->
        Logger.warning("capture #{code}: extraction not queued: #{reason}")
        nil
    end
  end

  @doc """
  Withdraws the queued extraction jobs on `runner`'s tree whose page is
  gone or archived, when `runner` is of the `memory` pool; anything else is
  left alone. Returns how many were withdrawn.
  """
  def withdraw_gone(%Runner{pool: @pool, board_id: root_id}) do
    from(j in Job,
      as: :job,
      where:
        j.root_board_id == ^root_id and j.pool == @pool and j.kind == @kind and
          is_nil(j.card_id) and j.status == "queued",
      where:
        not exists(
          from(p in Page,
            where: p.code == parent_as(:job).prompt and is_nil(p.archived_at),
            select: 1
          )
        )
    )
    |> Repo.all()
    |> Enum.count(&match?({:ok, _}, Runners.withdraw_job(&1, gone(&1))))
  end

  def withdraw_gone(%Runner{}), do: 0

  defp gone(%Job{prompt: code}), do: "its capture page #{code} is gone or archived"
end

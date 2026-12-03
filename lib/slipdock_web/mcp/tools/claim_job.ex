defmodule SlipdockWeb.MCP.Tools.ClaimJob do
  @moduledoc """
  Takes the next runner job of a pool, so a Claude session works the same
  queue as the machines' runners rather than racing them for the same card (see
  `Slipdock.Runners`).
  """
  @behaviour SlipdockWeb.MCP.Tool

  alias Slipdock.Runners
  alias SlipdockWeb.API.Authorize
  alias SlipdockWeb.API.JSON, as: V
  alias SlipdockWeb.MCP.Args

  @impl true
  def name, do: "claim_job"

  @impl true
  def title, do: "Take a runner job"

  @impl true
  def description,
    do:
      "Takes the oldest job queued for a runner pool on a board, with a 20-minute " <>
        "lease. Work its card, report with job_progress between steps (stop if it says " <>
        "cancel), end with finish_job. Says \"nothing queued\" or why work is held. " <>
        "Owner or pool grantee."

  @impl true
  def input_schema do
    %{
      type: "object",
      properties: %{
        board: %{type: "string", description: "Board id, code or name."},
        pool: %{type: "string", description: "The runner pool, e.g. default."}
      },
      required: ["board", "pool"],
      additionalProperties: false
    }
  end

  @impl true
  def read_only?, do: false

  @impl true
  def call(args, context) do
    auth = Args.auth(context)

    with {:ok, ref} <- Args.required(args, "board"),
         {:ok, pool} <- Args.required(args, "pool"),
         {:ok, board} <- Args.refusal(Authorize.fetch_board(auth, ref, :write)),
         {:ok, runner} <-
           Args.refusal(Runners.session_runner(board, pool, context.token, context.user)) do
      case Runners.claim(runner) do
        # Every idle poll is a model call: the empty answer is kept tiny.
        nil ->
          case Runners.held(board, runner.pool) do
            nil ->
              {:ok, "nothing queued"}

            %{job: nil, reason: reason} ->
              {:ok, "nothing queued to take: #{reason}"}

            %{job: job, reason: reason} ->
              {:ok, "nothing queued to take: job ##{job.id} waits while #{reason}"}
          end

        job ->
          # The answered question it carries on from, and the handoff, as
          # data beside the prompt that already says them (#1115); an
          # `anyone`-tier job's are their ids alone (#3531).
          %{wait: wait, handoff: handoff, profile: profile} = V.claim_context(job)

          {:ok,
           %{
             job: job.id,
             kind: job.kind,
             card: job.card_id,
             # The card's profile (#1953), nil with profiles off.
             profile: profile,
             # nil for a job with no card (a memory pool's, #4379).
             card_url:
               job.card_id &&
                 context.base_url <> "/boards/#{job.board_id}/cards/#{job.card_id}",
             lease_seconds: Runners.lease_for(runner),
             # With the card's bar, when it has one (#1622).
             prompt: Runners.claimed_prompt(job),
             wait: wait,
             handoff: handoff
           }}
      end
    end
  end
end

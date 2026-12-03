defmodule SlipdockWeb.MCP.Tools.JobProgress do
  @moduledoc """
  A heartbeat for a job taken with `claim_job`, with an optional `step` (the
  job's latest progress message, shown against the job, #1668) and an
  optional `note` (a comment on its card).
  """
  @behaviour SlipdockWeb.MCP.Tool

  alias Slipdock.{Boards, Runners}
  alias SlipdockWeb.MCP.Args
  alias SlipdockWeb.MCP.Tools.FinishJob

  @impl true
  def name, do: "job_progress"

  @impl true
  def title, do: "Report on a runner job"

  @impl true
  def description,
    do:
      "Renews a claimed job's lease. step: what you're doing now, shown on the job; on an epic, " <>
        "name the subcard you're on (\"#12 CI running\") and it shows the job as its loop. " <>
        "note: also a card comment. Answers ok, or cancel: stop, finish_job cancelled."

  @impl true
  def input_schema do
    %{
      type: "object",
      properties: %{
        job: %{type: "integer"},
        step: %{type: "string"},
        note: %{type: "string"}
      },
      required: ["job"],
      additionalProperties: false
    }
  end

  @impl true
  def read_only?, do: false

  @impl true
  def call(args, context) do
    with {:ok, job, card, runner} <- FinishJob.session_job(args, context),
         {:ok, note} <- Args.optional(args, "note"),
         {:ok, step} <- Args.optional(args, "step"),
         {:ok, answer} <- Args.refusal(Runners.heartbeat(runner, job.id, note, step: step)) do
      # A job with no card (#4379) keeps its note in its log alone.
      if note && card, do: Boards.Comments.add_comment(card, note, by: context.user)
      {:ok, %{job: job.id, status: to_string(answer)}}
    end
  end
end

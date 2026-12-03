defmodule SlipdockWeb.API.JobController do
  @moduledoc """
  Runners and their jobs, for the board's people (see `Slipdock.Runners`).

  Making and revoking runners is the board owner's, like automation rules:
  a runner runs whatever its rules send it. Reading a card's jobs needs read
  access to the card, and cancelling one needs write.

  This is the side people and agents use with an ordinary API token. The
  runners themselves use `SlipdockWeb.API.RunnerController`.
  """
  use SlipdockWeb, :controller

  alias Slipdock.{Boards, Runners}
  alias Slipdock.Runners.{Runner, Setup}
  alias SlipdockWeb.API.{Authorize, CardWrites}
  alias SlipdockWeb.API.JSON, as: V

  action_fallback SlipdockWeb.API.FallbackController

  def runners(conn, %{"board" => ref}) do
    with {:ok, board} <- Authorize.fetch_board(conn, ref, :owner) do
      json(conn, %{runners: Enum.map(Runners.list_runners(board), &V.runner/1)})
    end
  end

  @doc """
  Makes a runner with a token of its own, for a client of the runner
  protocol somebody writes themselves. The token is in this reply and
  nowhere else, ever. (The shell and PowerShell runners it was for were
  retired, #2582: a machine's runners are added on its page.)
  """
  def create_runner(conn, %{"board" => ref} = params) do
    attrs = Map.take(params, ["name", "pool", "settings"])

    with {:ok, board} <- Authorize.fetch_board(conn, ref, :owner),
         {:ok, runner, token} <- Runners.create_runner(board, attrs, conn.assigns.current_user) do
      conn
      |> put_status(:created)
      |> json(%{runner: V.runner(runner), token: token})
    end
  end

  @doc """
  The "Connect a runner" wizard (see `Slipdock.Runners.Setup`): `scenario`
  (`daemon`, `loop`, `cloud`, `chatgpt`) and its options, plus `column` to
  add a rule sending that list's cards (or `rule_id` for one already there).
  Answers with the steps to follow. `server` and `windows`, the shell and
  PowerShell runners, were retired (#2582) and are refused; `runner` and
  `token` are always null now, kept so the answer reads the same. The
  `daemon` scenario (#2572) makes a one-time enrolment key for the board,
  in the steps and as `enrolment_key`, once; machines are the account's, so
  a token limited to some boards is refused it, as `/api/machines` does.
  """
  def setup(conn, %{"board" => ref} = params) do
    with :ok <- machine_scope(conn, params["scenario"]),
         {:ok, board} <- Authorize.fetch_board(conn, ref, :owner) do
      case Setup.connect(board, params, conn.assigns.current_user, base_url(conn)) do
        {:ok, result} ->
          conn
          |> put_status(:created)
          |> json(%{
            setup: result.setup,
            runner: nil,
            token: nil,
            automation: result.rule && V.automation(result.rule),
            alert_automation: result.alert_rule && V.automation(result.alert_rule),
            enrolment_key: result.enrolment_key
          })

        {:error, message} ->
          {:error, :unprocessable_entity, message}
      end
    end
  end

  defp machine_scope(conn, "daemon") do
    case conn.assigns[:api_token] do
      %{scope_boards: [_ | _]} ->
        {:error, :forbidden,
         "this API token is limited to some boards, so it can't enrol a machine: machines " <>
           "belong to the account (use a token without a board limit)"}

      _ ->
        :ok
    end
  end

  defp machine_scope(_conn, _scenario), do: :ok

  @doc """
  One runner and everything known about it: who made it, the session's API
  token, the job it holds, how its jobs ended, its latest jobs and the rules
  that feed its pool.
  """
  def show_runner(conn, %{"board" => ref, "id" => id} = params) do
    with {:ok, board} <- Authorize.fetch_board(conn, ref, :owner),
         {:ok, runner} <- Runners.find_runner(board, id) do
      d = Runners.runner_details(runner, limit: min(limit(params["limit"], 10), 50))
      text? = Authorize.job_text?(conn, board)

      json(conn, %{
        runner:
          V.runner(runner)
          |> Map.merge(%{
            created_by: d.created_by && (d.created_by.name || d.created_by.email),
            api_token:
              d.api_token &&
                %{
                  id: d.api_token.id,
                  label: d.api_token.label,
                  scope: d.api_token.scope,
                  last_used_at: d.api_token.last_used_at,
                  expires_at: d.api_token.expires_at
                },
            current_job: d.current_job && V.job(d.current_job, text?),
            job_counts: d.job_counts,
            jobs_total: d.jobs_total,
            # The list, not the logs: `slipdock job <id>` has those.
            recent_jobs:
              Enum.map(
                d.recent_jobs,
                &(&1 |> V.job(text?) |> Map.drop([:prompt, :log_tail, :output]))
              ),
            rules: Enum.map(d.rules, &%{id: &1.id, name: &1.name, board_id: &1.board_id})
          })
      })
    end
  end

  @doc """
  A runner's steps again. Every runner with a token of its own is a retired
  shell runner (#2582, `Setup.retired?/1`), so its steps are the move onto
  a machine.
  """
  def runner_setup(conn, %{"board" => ref, "id" => id}) do
    with {:ok, board} <- Authorize.fetch_board(conn, ref, :owner),
         {:ok, runner} <- Runners.find_runner(board, id),
         :ok <- not_session(runner),
         :ok <- not_machine(runner) do
      json(conn, %{
        setup: Setup.regenerate(runner, board, base_url(conn)),
        runner: V.runner(runner)
      })
    end
  end

  @doc """
  Retired with the shell runners (#2582): the prompt that had Claude write
  a shell runner's hooks, and new answers for its install. Both answer 410
  Gone, saying where to go: a machine's runners and hooks are set on its
  page and in its own file.
  """
  def hook_prompt(_conn, _params), do: {:error, :gone, Setup.retired_message()}

  def update_setup(_conn, _params), do: {:error, :gone, Setup.retired_message()}

  @doc "A new token for a runner (the old one stops working), with its steps written out for it."
  def rotate_token(conn, %{"board" => ref, "id" => id}) do
    with {:ok, board} <- Authorize.fetch_board(conn, ref, :owner),
         {:ok, runner} <- Runners.find_runner(board, id),
         :ok <- not_session(runner),
         :ok <- not_machine(runner),
         {:ok, runner, token} <- Runners.rotate_token(runner) do
      json(conn, %{
        token: token,
        runner: V.runner(runner),
        setup: Setup.regenerate(runner, board, base_url(conn), token)
      })
    end
  end

  defp base_url(conn), do: SlipdockWeb.BaseURL.from_conn(conn)

  # A Claude session's runner is made by its first claim and authenticated by
  # the session's API token: it has no answers, steps or token of its own, and
  # its instructions are in the session's task, which the server never sees.
  # A machine's runner (#2571) has no token or setup steps of its own: its
  # machine key authenticates it, and its settings are on the machine's page.
  defp not_machine(runner) do
    if Runner.machine?(runner) do
      {:error, :unprocessable_entity,
       "“#{runner.name}” is a machine's runner, so it has no setup steps or token of its own: " <>
         "change it on the machine's page (Account › Machines) or with slipdock machine " <>
         "set-runner."}
    else
      :ok
    end
  end

  defp not_session(runner) do
    if Runner.session?(runner) do
      {:error, :unprocessable_entity,
       "“#{runner.name}” is a Claude or ChatGPT session, so it has no setup steps or token of its " <>
         "own: its instructions are in the session's own task. To change them, run " <>
         "Connect a runner again (slipdock runner new <board> --scenario loop|cloud|chatgpt) and " <>
         "paste the new ones into the task."}
    else
      :ok
    end
  end

  def delete_runner(conn, %{"board" => ref, "id" => id}) do
    with {:ok, board} <- Authorize.fetch_board(conn, ref, :owner),
         {:ok, runner} <- Runners.find_runner(board, id),
         {:ok, _} <- Runners.delete_runner(runner) do
      json(conn, %{ok: true})
    end
  end

  @doc "The jobs on the board's tree, newest first. `status` narrows them (`open` for all unfinished)."
  def index(conn, %{"board" => ref} = params) do
    with {:ok, board} <- Authorize.fetch_board(conn, ref, :read) do
      jobs = Runners.list_jobs(board, status: params["status"], limit: limit(params["limit"]))
      text? = Authorize.job_text?(conn, board)
      json(conn, %{jobs: Enum.map(jobs, &V.job(&1, text?))})
    end
  end

  def card_jobs(conn, %{"id" => id}) do
    with {:ok, card} <- CardWrites.fetch_card(id),
         :ok <- Authorize.card(conn, card, :read) do
      text? = Authorize.job_text?(conn, card)
      json(conn, %{jobs: Enum.map(Runners.list_card_jobs(card.id), &V.job(&1, text?))})
    end
  end

  def show(conn, %{"id" => id}) do
    with {:ok, job, card} <- fetch_job(conn, id, :read) do
      json(conn, %{job: V.job(job, Authorize.job_text?(conn, card))})
    end
  end

  @doc """
  The job's live log so far (#1870), as JSON Lines: one line per line of its
  agent's transcript, from line `from` (0-based, default 0). `X-Transcript-Lines`
  says how many lines the server holds, which is the `from` for the next read,
  and `X-Transcript-Capped: true` that the log hit its size limit.
  """
  def transcript(conn, %{"id" => id} = params) do
    with {:ok, job, _card} <- fetch_job(conn, id, :read) do
      from = from_param(params["from"])

      conn
      |> put_resp_content_type("application/x-ndjson")
      |> put_resp_header("x-transcript-lines", to_string(job.transcript_lines))
      |> put_resp_header("x-transcript-capped", to_string(job.transcript_capped))
      |> send_resp(200, Slipdock.Runners.Transcript.read(job, from))
    end
  end

  @doc """
  The job's live log read as lines (#1871): one entry per message, tool call
  or tool result, from transcript line `from` on (`Slipdock.Runners.TranscriptView`).
  `next` is the `from` for the next read, and `job.open` whether more can
  come. `slipdock job --log` and `--follow` read this.
  """
  def log(conn, %{"id" => id} = params) do
    with {:ok, job, _card} <- fetch_job(conn, id, :read) do
      from = from_param(params["from"])

      entries =
        job
        |> Slipdock.Runners.Transcript.read(from)
        |> Slipdock.Runners.TranscriptView.entries(from)
        |> Enum.map(&V.log_entry/1)

      json(
        conn,
        job |> V.job_log(from, max(job.transcript_lines, from)) |> Map.put(:entries, entries)
      )
    end
  end

  defp from_param(value) do
    case Integer.parse(to_string(value || "0")) do
      {n, ""} when n >= 0 -> n
      _ -> 0
    end
  end

  @doc """
  Keep this log (#1872), made from `SlipdockWeb.Ops.KeepJobLog` (#3188):
  writes the ended job's live log as a page in its
  card's folder, `Pass <card> (<date>)`, links it from the job and stops it
  expiring. Keeping it again answers the same page. Needs write access to
  the card.
  """
  def keep(conn, params), do: SlipdockWeb.Ops.REST.run(conn, SlipdockWeb.Ops.KeepJobLog, params)

  def cancel(conn, %{"id" => id}) do
    with {:ok, job, card} <- fetch_job(conn, id, :write) do
      case Runners.cancel_job(job) do
        {:ok, job} -> json(conn, %{job: V.job(job, Authorize.job_text?(conn, card))})
        {:error, message} -> {:error, :unprocessable_entity, message}
      end
    end
  end

  ## Pausing ----------------------------------------------------------------
  #
  # The brake (#1116, `Slipdock.Runners.Pause`): the board's owner holds its
  # tree, or one pool on it, with a reason. Anyone owning the board can
  # pull it, agents included; letting it off is a person's (`Runners.resume`).

  @doc "The open pauses on the board's tree: `{\"pauses\": [...]}`."
  def pauses(conn, %{"board" => ref}) do
    with {:ok, board} <- Authorize.fetch_board(conn, ref, :read) do
      json(conn, %{pauses: Enum.map(Runners.pauses(board), &V.pause/1)})
    end
  end

  @doc "Pauses the tree, or `pool` on it, with a required `reason`."
  def pause(conn, %{"board" => ref} = params) do
    with {:ok, board} <- Authorize.fetch_board(conn, ref, :owner) do
      case Runners.pause(board, params, conn.assigns.current_user, Slipdock.Actor.from_conn(conn)) do
        {:ok, pause} -> conn |> put_status(:created) |> json(%{pause: V.pause(pause)})
        {:error, %Ecto.Changeset{}} = error -> error
        {:error, message} -> {:error, :conflict, message}
      end
    end
  end

  @doc "Resumes the pause with exactly this `pool` (none: the whole-tree one)."
  def resume(conn, %{"board" => ref} = params) do
    with {:ok, board} <- Authorize.fetch_board(conn, ref, :owner) do
      user = conn.assigns.current_user

      case Runners.resume(board, params["pool"], user, Slipdock.Actor.from_conn(conn)) do
        {:ok, pause} ->
          json(conn, %{pause: V.pause(Runners.with_paused_by(pause))})

        {:error, "only a person" <> _ = message} ->
          {:error, :forbidden, message}

        {:error, message} ->
          {:error, :unprocessable_entity, message}
      end
    end
  end

  ## A session taking jobs ---------------------------------------------------
  #
  # A Claude session (`/loop`, a scheduled task) takes jobs with the API token
  # it already has, as a runner of its own (see `Runners.session_runner/4`).
  # The same queue, leases and cancels as the runner protocol, in JSON.

  @doc """
  Takes the oldest queued job of `pool` on the board's tree, or answers
  `{"job": null}` — with `held`, the reason, when work is held: `paused`
  when the pool or tree is, else `waiting` (`job`, `card_id`, `reason`)
  for the oldest job something holds back. `wait` (seconds, at most 20)
  waits for one to arrive.
  """
  def claim(conn, %{"board" => ref} = params) do
    with {:ok, board} <- Authorize.fetch_board(conn, ref, :write),
         {:ok, pool} <- need(params["pool"], "pool"),
         {:ok, runner} <- session(board, pool, conn) do
      case Runners.claim(runner, min(limit(params["wait"], 0), 20) * 1000) do
        nil ->
          json(conn, Map.merge(%{job: nil}, waiting(board, pool)))

        job ->
          json(
            conn,
            Map.merge(
              # The prompt with the card's bar, when it has one (#1622).
              %{
                job:
                  job
                  |> V.claimed_job()
                  # The card's profile (#1953), nil with profiles off.
                  |> Map.put(:profile, Runners.job_profile(job)),
                lease_seconds: Runners.lease_for(runner)
              },
              context(job)
            )
          )
      end
    end
  end

  # The answered question a job carries on from, and the card's handoff,
  # beside the prompt that already says them (#1115).
  # An `anyone`-tier job's are their ids alone (#3531, `V.claim_context/1`).
  defp context(job), do: job |> V.claim_context() |> Map.take([:wait, :handoff])

  # No job to take, but work held (paused, WIP full, waiting on a card in
  # progress): say why, so an empty answer isn't read as an empty queue.
  defp waiting(board, pool) do
    case Runners.held(board, pool) do
      nil ->
        %{}

      %{job: nil, pause: pause, reason: reason} ->
        %{held: reason, paused: V.pause(pause)}

      %{job: job, reason: reason} ->
        %{held: reason, waiting: %{job: job.id, card_id: job.card_id, reason: reason}}
    end
  end

  @doc """
  A session saying it is still at work: renews the lease, keeps `log` as the
  log tail, keeps `step` as the job's latest progress message (#1668: shown
  against the job and never a comment on the card; a subcard an epic's job
  names in it shows that job as its loop, #2899) and posts `note`, if given, as a comment
  on the card. Answers `{"status": "ok"}` or `{"status": "cancel"}` — stop,
  somebody cancelled it.

  The agent a runner started for the job (it sends the job's id as
  `x-slipdock-job`) may report on it too, as a session does; the log tail
  stays the runner's.
  """
  def progress(conn, %{"id" => id} = params) do
    with {:ok, job, card} <- fetch_job(conn, id, :write),
         {:ok, runner, reporter} <- reporter(job, conn),
         log = if(reporter == :session, do: params["log"] || params["note"]),
         {:ok, answer} <- Runners.heartbeat(runner, job.id, log, step: params["step"]) do
      note = blank(params["note"])

      # A job with no card (#4379) keeps its note in its log alone.
      if note && match?(%Boards.Card{}, card),
        do: Boards.Comments.add_comment(card, note, by: conn.assigns.current_user)

      json(conn, %{status: to_string(answer)})
    end
  end

  # Who may report on a job: the session that claimed it, or the agent its
  # runner started for it (#1668).
  defp reporter(job, conn) do
    with {:error, :forbidden, _} = refused <- session_job(job, conn) |> with_kind(:session) do
      case Runners.job_agent_runner(job.id, Slipdock.Actor.from_conn(conn).job_id) do
        {:ok, runner} -> {:ok, runner, :agent}
        {:error, :not_found} -> refused
      end
    end
  end

  defp with_kind({:ok, runner}, kind), do: {:ok, runner, kind}
  defp with_kind(error, _kind), do: error

  @doc """
  A session saying the job has ended: `outcome` (done, failed, cancelled,
  timeout) and a `summary`. `outcome: "waiting"` with a `wait` object
  (`needs` or `questions`, `on`, `choices`) asks a person and parks the job, both or
  neither: the answer starts a fresh job.
  """
  def finish(conn, %{"id" => id, "outcome" => "waiting"} = params) do
    with {:ok, job, card} <- fetch_job(conn, id, :write),
         :ok <- waits_on_card(job, card),
         {:ok, runner} <- session_job(job, conn),
         {:ok, wait} <- wait_param(params["wait"]) do
      open = fn job ->
        case CardWrites.open_wait(conn, card, Map.put(wait, "job_id", job.id)) do
          {:error, _status, message} -> {:error, message}
          other -> other
        end
      end

      case Runners.finish_waiting(runner, job.id, open, %{output: params["summary"]}) do
        {:ok, job, wait} ->
          json(conn, %{job: V.job(job, Authorize.job_text?(conn, card)), wait: V.wait(wait)})

        {:error, :not_found} ->
          {:error, :forbidden, "this job wasn't claimed with this token"}

        {:error, %Ecto.Changeset{}} = error ->
          error

        {:error, message} ->
          {:error, :unprocessable_entity, message}
      end
    end
  end

  def finish(conn, %{"id" => id} = params) do
    outcome = params["outcome"] || "done"

    with {:ok, job, card} <- fetch_job(conn, id, :write),
         {:ok, runner} <- session_job(job, conn),
         :ok <- outcome(outcome),
         {:ok, job} <-
           Runners.finish(runner, job.id, %{
             status: outcome,
             exit: if(outcome == "done", do: 0, else: 1),
             output: params["summary"]
           }) do
      json(conn, %{job: V.job(job, Authorize.job_text?(conn, card))})
    end
  end

  # A wait is asked on a card: a job with none finishes as it went.
  defp waits_on_card(_job, %Boards.Card{}), do: :ok

  defp waits_on_card(job, _board),
    do:
      {:error, :unprocessable_entity,
       "job ##{job.id} has no card to wait on: finish it done or failed"}

  defp session(board, pool, conn) do
    case Runners.session_runner(board, pool, conn.assigns.api_token, conn.assigns.current_user) do
      {:ok, runner} -> {:ok, runner}
      {:error, :forbidden, message} -> {:error, :forbidden, message}
      {:error, message} when is_binary(message) -> {:error, :unprocessable_entity, message}
      {:error, %Ecto.Changeset{} = changeset} -> {:error, changeset}
    end
  end

  defp session_job(job, conn) do
    case Runners.session_job_runner(job.id, conn.assigns.api_token) do
      {:ok, runner} -> {:ok, runner}
      {:error, :not_found} -> {:error, :forbidden, "this job wasn't claimed with this token"}
    end
  end

  defp outcome(outcome) when outcome in ["done", "failed", "cancelled", "timeout"], do: :ok

  defp outcome(other),
    do:
      {:error, :unprocessable_entity,
       "outcome “#{other}” must be done, failed, cancelled, timeout or waiting (with wait)"}

  defp wait_param(%{} = wait), do: {:ok, wait}

  defp wait_param(_),
    do: {:error, :unprocessable_entity, "outcome waiting needs wait: {\"needs\": \"…\"}"}

  defp need(value, key) do
    case blank(value) do
      nil -> {:error, :unprocessable_entity, "#{key} is required"}
      value -> {:ok, value}
    end
  end

  defp blank(value) when is_binary(value),
    do: if(String.trim(value) == "", do: nil, else: String.trim(value))

  defp blank(_), do: nil

  # The job, and what it is asked of: its card, or for a job with no card
  # (a memory pool's extraction, #4379) its board.
  defp fetch_job(conn, id, need) do
    with %{} = job <- Runners.get_job(id) || {:error, :not_found, "job"},
         {:ok, held_by} <- job_holder(conn, job, need) do
      {:ok, job, held_by}
    end
  end

  defp job_holder(conn, %{card_id: nil} = job, need) do
    with %{} = board <- Boards.get_board_record(job.board_id) || {:error, :not_found, "job"},
         :ok <- Authorize.board(conn, board, need),
         do: {:ok, board}
  end

  defp job_holder(conn, job, need) do
    with %{} = card <- Boards.Cards.get_card(job.card_id) || {:error, :not_found, "job"},
         :ok <- Authorize.card(conn, card, need),
         do: {:ok, card}
  end

  defp limit(value, default \\ 50)
  defp limit(nil, default), do: default

  defp limit(value, default) do
    case Integer.parse(to_string(value)) do
      {n, _} when n > 0 -> n
      _ -> default
    end
  end
end

defmodule Slipdock.Deployments do
  @moduledoc """
  The deployments ledger (#1134): what was deployed where and when, written
  by CI and read by `Slipdock.Dora` and a card's shipped lines. Deploys hang
  off the project's board, never as cards.

  Nothing gets in unless the board's "Delivery metrics" switch is on
  (`delivery_metrics`): while it is off every write answers `{:error, :off}`,
  so no data accumulates where nobody can see it.

  Rows are written only here — started, then finished once — and never
  edited after that.
  """

  import Ecto.Query

  alias Slipdock.Boards.Board
  alias Slipdock.Deployments.Deployment
  alias Slipdock.Repo

  # A release that failed before anything reached the environment (#2820).
  # `stage` is nil on most rows, and `nil in [...]` is NULL in SQL, hence
  # the coalesce.
  defmacrop pre_deploy_failure?(d) do
    quote do
      unquote(d).status == "failed" and
        fragment("coalesce(?, '') = ANY(?)", unquote(d).stage, ^Deployment.pre_deploy_stages())
    end
  end

  # What a deploy writes on its cards (shipped, a release settled) is the
  # server's own: the board's deploy token is behind it, no person (#3169).
  @deploy_reason "a deploy recorded with the board's deploy token"

  @doc "Whether `board` takes deploys and shows delivery metrics."
  def enabled?(%Board{delivery_metrics: on}), do: on == true

  @doc "What to tell someone whose board has delivery metrics off."
  def off_message(%Board{} = board) do
    "delivery metrics are off for board #{board.code}: turn them on in the board's settings " <>
      "(Delivery metrics), or `slipdock set-board #{board.code} --delivery-metrics`"
  end

  @doc """
  Records a deploy starting on `board`: `{:ok, deployment}`, `{:error, :off}`
  while the switch is off, or `{:error, changeset}`.

  `attrs` are `environment`, `sha` and optionally `tag`, `previous_sha`,
  `commits` (see `prepare_commits/2`: the cards are found here), `rollback`, `source`, `started_at` and — for a deploy
  recorded after the fact, such as a backfill — `status` and `finished_at`.
  `previous_sha` defaults to the environment's last succeeded deploy. A
  backfill (`source: "backfill"`) of a sha the environment already has
  answers `{:existing, deployment}` rather than recording it again.
  """
  def start(%Board{} = board, attrs) do
    Slipdock.Policy.as_system(@deploy_reason, fn -> start_deploy(board, attrs) end)
  end

  defp start_deploy(board, attrs) do
    attrs = Map.new(attrs, fn {k, v} -> {to_string(k), v} end)

    cond do
      not enabled?(board) -> {:error, :off}
      existing = backfilled_already(board, attrs) -> {:existing, existing}
      true -> insert(board, attrs)
    end
  end

  # A backfill run twice records nothing twice: keyed on board, environment
  # and sha, whatever recorded the first.
  defp backfilled_already(board, %{"source" => "backfill", "environment" => env, "sha" => sha})
       when is_binary(env) and is_binary(sha) do
    Repo.one(
      from d in Deployment,
        where:
          d.board_id == ^board.id and d.environment == ^env and d.sha == ^String.downcase(sha) and
            not pre_deploy_failure?(d),
        order_by: [asc: d.id],
        limit: 1
    )
  end

  defp backfilled_already(_board, _attrs), do: nil

  defp insert(board, attrs) do
    {commits, card_ids} = prepare_commits(board, attrs["commits"] || [])

    attrs =
      attrs
      |> Map.put("commits", commits)
      |> Map.put("card_ids", card_ids)
      |> Map.put_new("started_at", DateTime.utc_now())
      |> Map.put_new_lazy("previous_sha", fn -> last_sha(board, attrs["environment"]) end)
      |> Map.put_new("status", "started")

    %Deployment{board_id: board.id}
    |> Deployment.start_changeset(attrs)
    |> Repo.insert()
    |> tap(&broadcast(board, &1))
    |> tap(&if(attrs["source"] != "backfill", do: post_shipped(&1)))
    |> Slipdock.Releases.deployment_recorded()
  end

  # A deploy that succeeded is a line on each epic it ships cards of (#1881).
  # Each card it names gets the step `Shipped to <environment>` (#2022).
  defp post_shipped({:ok, %Deployment{status: "succeeded"} = deployment}) do
    Slipdock.EpicLog.shipped(deployment)
    Slipdock.StepStatus.shipped(deployment)
  end

  defp post_shipped(_result), do: :ok

  @doc """
  Records a failed release attempt on `board` (#2820): where it failed
  (`stage`: build, test, merge, deploy or health) and its CI run
  (`run_url`), with the commits since the environment's last succeeded
  deploy, so each card they name shows the failure.

  When the deploy job had already recorded this attempt (the environment's
  latest record of this sha, started or failed, with no stage yet and the
  same run or none), that record is the one finished as failed at `stage`:
  one attempt is one row. Otherwise a new row is recorded, already failed.

  `{:ok, deployment}`, `{:error, :off}` or `{:error, changeset}`.
  """
  def record_failure(%Board{} = board, attrs) do
    Slipdock.Policy.as_system(@deploy_reason, fn -> fail(board, attrs) end)
  end

  defp fail(board, attrs) do
    attrs = Map.new(attrs, fn {k, v} -> {to_string(k), v} end)

    cond do
      not enabled?(board) ->
        {:error, :off}

      own = own_attempt(board, attrs) ->
        own
        |> Deployment.fail_changeset(attrs, DateTime.utc_now())
        |> Repo.update()
        |> tap(&broadcast(board, &1))
        |> Slipdock.Releases.deployment_recorded()

      true ->
        {commits, card_ids} = prepare_commits(board, attrs["commits"] || [])
        now = DateTime.utc_now()

        attrs =
          attrs
          |> Map.merge(%{"commits" => commits, "card_ids" => card_ids, "status" => "failed"})
          |> Map.put_new("started_at", now)
          |> Map.put_new("finished_at", now)
          |> Map.put_new_lazy("previous_sha", fn -> last_sha(board, attrs["environment"]) end)

        %Deployment{board_id: board.id}
        |> Deployment.failure_changeset(attrs)
        |> Repo.insert()
        |> tap(&broadcast(board, &1))
        |> Slipdock.Releases.deployment_recorded()
    end
  end

  # The deploy job's own record of this attempt, if it made one.
  defp own_attempt(board, %{"environment" => env, "sha" => sha} = attrs)
       when is_binary(env) and is_binary(sha) do
    run_url = attrs["run_url"]

    latest =
      Repo.one(
        from d in Deployment,
          where:
            d.board_id == ^board.id and d.environment == ^env and
              d.sha == ^String.downcase(sha),
          order_by: [desc: d.id],
          limit: 1
      )

    case latest do
      %Deployment{status: status, stage: nil} = d
      when status in ["started", "failed"] and
             (is_nil(d.run_url) or d.run_url == run_url) ->
        d

      _ ->
        nil
    end
  end

  defp own_attempt(_board, _attrs), do: nil

  @doc """
  Finishes deploy `id` on `board` as `succeeded` or `failed`. A deploy that
  isn't this board's is `{:error, :not_found}`; one already finished is a
  changeset error.
  """
  def finish(%Board{} = board, id, status, opts \\ []) do
    Slipdock.Policy.as_system(@deploy_reason, fn -> finish_deploy(board, id, status, opts) end)
  end

  defp finish_deploy(board, id, status, opts) do
    at = Keyword.get_lazy(opts, :at, &DateTime.utc_now/0)

    cond do
      not enabled?(board) ->
        {:error, :off}

      deployment = get(board, id) ->
        deployment
        |> Deployment.finish_changeset(to_string(status), at)
        |> Repo.update()
        |> tap(&broadcast(board, &1))
        |> tap(&post_shipped/1)
        |> Slipdock.Releases.deployment_recorded()

      true ->
        {:error, :not_found}
    end
  end

  @doc "Deploy `id` if it is `board`'s, else nil."
  def get(%Board{id: board_id}, id) do
    case Integer.parse(to_string(id)) do
      {id, ""} -> Repo.get_by(Deployment, id: id, board_id: board_id)
      _ -> nil
    end
  end

  @doc "The environment's last succeeded deploy on `board`, or nil."
  def last_succeeded(%Board{id: board_id}, environment) when is_binary(environment) do
    Repo.one(
      from d in Deployment,
        where:
          d.board_id == ^board_id and d.environment == ^environment and
            d.status == "succeeded",
        order_by: [desc: d.finished_at, desc: d.id],
        limit: 1
    )
  end

  def last_succeeded(_board, _environment), do: nil

  @doc """
  What shipped just before `at` on `board`'s tree (#4942): the
  environment's last succeeded deploy that finished by then, on any board
  of the tree, with the cards it shipped (`{deployment, cards}`, the cards
  by id), or nil with none on record. A suggestion for whoever reads an
  error card; nothing here sets an incident's cause.
  """
  def suspect(%Board{} = board, environment, %DateTime{} = at) when is_binary(environment) do
    root = Board.root_id(board)

    deployment =
      Repo.one(
        from d in Deployment,
          join: b in Board,
          on: b.id == d.board_id,
          where:
            (b.id == ^root or b.root_id == ^root) and d.environment == ^environment and
              d.status == "succeeded" and not is_nil(d.finished_at) and d.finished_at <= ^at,
          order_by: [desc: d.finished_at, desc: d.id],
          limit: 1
      )

    if deployment do
      cards =
        Repo.all(
          from c in Slipdock.Boards.Card,
            where: c.id in ^deployment.card_ids,
            order_by: c.id
        )

      {deployment, cards}
    end
  end

  @doc "The environment's latest deploy on `board`, however it went, or nil."
  def latest(%Board{id: board_id}, environment) do
    Repo.one(
      from d in Deployment,
        where: d.board_id == ^board_id and d.environment == ^environment,
        order_by: [desc: d.started_at, desc: d.id],
        limit: 1
    )
  end

  @doc "The sha the environment last succeeded with on `board`: what the next deploy diffs from."
  def last_sha(board, environment) do
    case last_succeeded(board, environment) do
      %Deployment{sha: sha} -> sha
      nil -> nil
    end
  end

  @doc """
  `board`'s deploys started in a window, oldest first. Options: `:since`
  and `:until` (DateTimes), `:environment`, `:status`, and `deploys_only:
  true` to leave out the attempts that failed before reaching the
  environment (a build, test or merge failure, #2820), as DORA does.
  """
  def list(%Board{id: board_id}, opts \\ []) do
    Deployment
    |> where([d], d.board_id == ^board_id)
    |> filter(opts)
    |> order_by([d], asc: d.started_at, asc: d.id)
    |> Repo.all()
  end

  defp filter(query, opts) do
    Enum.reduce(opts, query, fn
      {:since, %DateTime{} = t}, q -> where(q, [d], d.started_at >= ^t)
      {:until, %DateTime{} = t}, q -> where(q, [d], d.started_at < ^t)
      {:environment, env}, q when is_binary(env) -> where(q, [d], d.environment == ^env)
      {:status, s}, q when is_binary(s) -> where(q, [d], d.status == ^s)
      {:deploys_only, true}, q -> where(q, [d], not pre_deploy_failure?(d))
      _, q -> q
    end)
  end

  @doc "The environments `board` has deployed to, most deploys first."
  def environments(%Board{id: board_id}) do
    Repo.all(
      from d in Deployment,
        where: d.board_id == ^board_id,
        group_by: d.environment,
        order_by: [desc: count(d.id), asc: d.environment],
        select: d.environment
    )
  end

  # -- The deploy token ------------------------------------------------------

  @doc """
  Issues `board` a new deploy token, replacing any it had: `{:ok, token,
  board}`. The token is returned this once; only its hash is kept. It
  records deploys for this board and does nothing else.
  """
  def issue_token(%Board{} = board) do
    token = "sdd_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

    with {:ok, board} <-
           board |> Ecto.Changeset.change(deploy_token_hash: hash(token)) |> Repo.update() do
      {:ok, token, board}
    end
  end

  @doc "Revokes `board`'s deploy token: nothing can record deploys for it until a new one."
  def revoke_token(%Board{} = board),
    do: board |> Ecto.Changeset.change(deploy_token_hash: nil) |> Repo.update()

  @doc "Whether `board` has a deploy token."
  def token?(%Board{deploy_token_hash: hash}), do: not is_nil(hash)

  @doc "The board a deploy token belongs to, or nil."
  def authenticate("sdd_" <> _ = token) do
    Repo.one(
      from b in Board,
        where: b.deploy_token_hash == ^hash(String.trim(token)) and is_nil(b.archived_at)
    )
  end

  def authenticate(_token), do: nil

  defp hash(token), do: :crypto.hash(:sha256, token)

  # -- Commits and the cards they name ------------------------------------------

  @default_card_ref ~r/#(\d+)\b/

  @doc "The pattern `board` finds card ids with: its own, or `#NNN`."
  def card_ref_regex(%Board{card_ref_pattern: pattern})
      when is_binary(pattern) and pattern != "" do
    case Regex.compile(pattern) do
      {:ok, regex} -> regex
      {:error, _} -> @default_card_ref
    end
  end

  def card_ref_regex(_board), do: @default_card_ref

  @doc "The card ids a commit message names, in order, each once."
  def card_refs(%Board{} = board, message) when is_binary(message) do
    board
    |> card_ref_regex()
    |> Regex.scan(message, capture: :all_but_first)
    |> Enum.flat_map(fn
      [id | _] ->
        case Integer.parse(id) do
          {n, ""} when n > 0 -> [n]
          _ -> []
        end

      _ ->
        []
    end)
    |> Enum.uniq()
  end

  def card_refs(_board, _message), do: []

  @doc """
  Commits as CI sends them, cleaned up and with the cards each names: only
  cards on `board`'s own tree count, so a commit can't put a shipped line on
  somebody else's card. Each is `%{"sha", "committed_at", "subject",
  "cards"}`; anything not a map with a sha is dropped. At most 1,000.
  """
  def prepare_commits(%Board{} = board, commits) when is_list(commits) do
    commits =
      commits
      |> Enum.take(1000)
      |> Enum.flat_map(fn
        %{} = c ->
          c = Map.new(c, fn {k, v} -> {to_string(k), v} end)
          sha = c["sha"]

          if is_binary(sha) and Regex.match?(~r/^[0-9a-fA-F]{7,64}$/, sha) do
            message = to_string(c["subject"] || c["message"] || "")

            [
              %{
                "sha" => String.downcase(sha),
                "committed_at" => committed_at(c["committed_at"]),
                "subject" =>
                  message |> String.split("\n", parts: 2) |> hd() |> String.slice(0, 300),
                "cards" => card_refs(board, message)
              }
            ]
          else
            []
          end

        _ ->
          []
      end)

    known = tree_cards(board, commits |> Enum.flat_map(& &1["cards"]) |> Enum.uniq())

    commits =
      Enum.map(commits, fn c ->
        %{c | "cards" => Enum.filter(c["cards"], &Enum.member?(known, &1))}
      end)

    {commits, commits |> Enum.flat_map(& &1["cards"]) |> Enum.uniq()}
  end

  def prepare_commits(_board, _commits), do: {[], []}

  defp committed_at(at) when is_binary(at) do
    case DateTime.from_iso8601(at) do
      {:ok, dt, _} -> dt |> DateTime.truncate(:second) |> DateTime.to_iso8601()
      _ -> nil
    end
  end

  defp committed_at(_), do: nil

  # The ids among `ids` of cards on the same tree as `board`.
  defp tree_cards(_board, []), do: []

  defp tree_cards(%Board{} = board, ids) do
    root = Board.root_id(board)

    Repo.all(
      from c in Slipdock.Boards.Card,
        join: b in Board,
        on: b.id == c.board_id,
        where: c.id in ^ids and (b.id == ^root or b.root_id == ^root),
        select: c.id
    )
  end

  # -- Shipped lines -----------------------------------------------------------

  @doc """
  Where `card` has shipped (#1134): for each environment, the latest
  succeeded deploy whose commits name it, latest first, as `%{environment,
  deployment_id, sha, tag, at, rolled_back}`. `rolled_back` is set when a
  later rollback in that environment went back to a sha deployed before it.
  Only deploys on boards whose delivery metrics are on count, so a board
  with them off shows nothing.
  """
  def shipped(%{id: card_id}) do
    shipping =
      Repo.all(
        from d in Deployment,
          join: b in Board,
          on: b.id == d.board_id,
          where:
            b.delivery_metrics and d.status == "succeeded" and
              fragment("? @> ?", d.card_ids, type(^[card_id], {:array, :integer})),
          distinct: [d.board_id, d.environment],
          order_by: [d.board_id, d.environment, desc: d.started_at, desc: d.id]
      )

    shipping
    |> Enum.map(fn d ->
      %{
        environment: d.environment,
        deployment_id: d.id,
        sha: d.sha,
        tag: d.tag,
        at: d.finished_at || d.started_at,
        rolled_back: rolled_back?(d)
      }
    end)
    |> Enum.sort_by(& &1.at, {:desc, DateTime})
  end

  @doc """
  Where `card`'s latest deploy attempt failed (#2820): for each
  environment, when the latest finished attempt whose commits name the card
  failed, `%{environment, deployment_id, sha, stage, run_url, at}`, latest
  first. A later succeeded deploy naming the card takes the line away. Only
  boards whose delivery metrics are on count.
  """
  def deploy_failed(%{id: card_id}) do
    Repo.all(
      from d in Deployment,
        join: b in Board,
        on: b.id == d.board_id,
        where:
          b.delivery_metrics and d.status in ["succeeded", "failed"] and
            fragment("? @> ?", d.card_ids, type(^[card_id], {:array, :integer})),
        distinct: [d.board_id, d.environment],
        order_by: [d.board_id, d.environment, desc: d.started_at, desc: d.id]
    )
    |> Enum.filter(&(&1.status == "failed"))
    |> Enum.map(fn d ->
      %{
        environment: d.environment,
        deployment_id: d.id,
        sha: d.sha,
        stage: d.stage,
        run_url: d.run_url,
        at: d.finished_at || d.started_at
      }
    end)
    |> Enum.sort_by(& &1.at, {:desc, DateTime})
  end

  @doc """
  A failed attempt in words: `Deploy failed at build · production ·
  https://… · 6 Nov 20:41` (without the stage or link when it has none),
  the time in `zone`.
  """
  def deploy_failed_text(%{} = f, zone \\ "Etc/UTC") do
    "Deploy failed" <>
      if(f.stage, do: " at #{f.stage}", else: "") <>
      " · #{f.environment}" <>
      if(f.run_url, do: " · #{f.run_url}", else: "") <>
      " · #{time_text(f.at, zone)}"
  end

  # A later rollback in the environment to a sha deployed before `d`.
  defp rolled_back?(%Deployment{} = d) do
    earlier =
      from e in Deployment,
        where:
          e.board_id == ^d.board_id and e.environment == ^d.environment and
            e.started_at < ^d.started_at,
        select: e.sha

    Repo.exists?(
      from r in Deployment,
        where:
          r.board_id == ^d.board_id and r.environment == ^d.environment and r.rollback and
            r.status == "succeeded" and r.started_at > ^d.started_at and
            r.sha in subquery(earlier)
    )
  end

  @doc """
  A shipped line in words: `Shipped to production · 1a2b3c4 · 19 Oct 14:32`,
  and a rollback past it. The time is in `zone` (the reader's, where there
  is one, #2022), UTC by default.
  """
  def shipped_text(%{} = s, zone \\ "Etc/UTC") do
    "Shipped to #{s.environment} · #{String.slice(s.sha, 0, 7)}" <>
      if(s.tag, do: " (#{s.tag})", else: "") <>
      " · #{time_text(s.at, zone)}" <>
      if(s.rolled_back, do: " · rolled back since", else: "")
  end

  @doc "A moment as `6 Nov 14:32` in `zone` (UTC when it isn't a zone this server knows)."
  def time_text(%DateTime{} = at, zone) do
    local =
      case DateTime.shift_zone(at, zone || "Etc/UTC") do
        {:ok, local} -> local
        {:error, _} -> at
      end

    Calendar.strftime(local, "%-d %b %H:%M")
  end

  @doc "Where a board's deploys are announced (the setup wizard waits on it)."
  def topic(%Board{id: id}), do: "deployments:board:#{id}"

  defp broadcast(board, {:ok, deployment}),
    do: Phoenix.PubSub.broadcast(Slipdock.PubSub, topic(board), {:deployment, deployment})

  defp broadcast(_board, _result), do: :ok
end

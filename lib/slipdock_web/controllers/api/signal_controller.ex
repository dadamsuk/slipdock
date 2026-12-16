defmodule SlipdockWeb.API.SignalController do
  @moduledoc """
  Error signals coming in (#4941, spec W-3962 §The endpoint): what an error
  tracker calls (PostHog's webhook destination, a Sentry alert), with the
  board's deploy token (`Authorization: Bearer sdd_…`), as
  `POST /api/deployments` is, never an API token. The board comes from the
  token.

      POST /api/signals   {fingerprint, title, message?, url?, environment?, seen_at?}

  Answers `201 {card}` for a new card, `200 {card}` when counted on the
  card that has it, `202 {dropped: "cap"}` past the hourly cap,
  `202 {ignored: "environment"}` for an environment other than
  production, and `422` naming a bad field. With the tree's *Error signals*
  switch off it answers `404`, as if it weren't there. What the server does
  with one is `Slipdock.Signals.record/3`. Rate-limited per board.
  """
  use SlipdockWeb, :controller

  alias Slipdock.{Deployments, RateLimit, Signals}

  plug :fetch_deploy_board
  plug :require_on
  plug :rate_limit

  # A storm is capped at five new cards an hour anyway; this bounds the work.
  @per_minute 300

  @fields ~w(fingerprint title message url environment seen_at)

  def create(conn, params) do
    case Signals.record(conn.assigns.board, Map.take(params, @fields)) do
      {:ok, :new, card} ->
        conn |> put_status(:created) |> json(%{card: card_json(card), result: "new"})

      {:ok, :counted, card} ->
        json(conn, %{card: card_json(card), result: "counted"})

      {:ok, :dropped, :cap} ->
        conn |> put_status(:accepted) |> json(%{dropped: "cap"})

      {:ok, :ignored, :environment} ->
        conn |> put_status(:accepted) |> json(%{ignored: "environment"})

      {:error, :off} ->
        not_found(conn)

      {:error, field, message} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{error: "#{field} #{message}", field: field})

      {:error, _reason} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{error: "the signal couldn't be filed"})
    end
  end

  defp card_json(card) do
    signal = Signals.for_card(card)

    %{
      id: card.id,
      title: card.title,
      board_id: card.board_id,
      column_id: card.column_id,
      url: "#{Slipdock.Automations.Runner.base_url()}/boards/#{card.board_id}/cards/#{card.id}",
      count: signal && signal.count
    }
  end

  defp fetch_deploy_board(conn, _opts) do
    case Deployments.authenticate(SlipdockWeb.UserAuth.bearer_token(conn)) do
      nil ->
        conn
        |> put_status(:unauthorized)
        |> json(%{
          error: "unauthorized: pass the board's deploy token as `Authorization: Bearer sdd_…`"
        })
        |> halt()

      board ->
        assign(conn, :board, board)
    end
  end

  # Off, the endpoint isn't there.
  defp require_on(conn, _opts) do
    if Signals.enabled?(conn.assigns.board), do: conn, else: conn |> not_found() |> halt()
  end

  defp not_found(conn), do: conn |> put_status(:not_found) |> json(%{error: "not found"})

  defp rate_limit(conn, _opts) do
    case RateLimit.hit("signals:#{conn.assigns.board.id}", @per_minute, 60_000) do
      :ok ->
        conn

      {:error, seconds} ->
        conn
        |> put_resp_header("retry-after", to_string(seconds))
        |> put_status(:too_many_requests)
        |> json(%{error: "too many signals for this board: try again in #{seconds}s"})
        |> halt()
    end
  end
end

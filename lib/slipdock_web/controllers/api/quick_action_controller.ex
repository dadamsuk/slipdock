defmodule SlipdockWeb.API.QuickActionController do
  @moduledoc """
  Quick actions over HTTP (#4527), for the CLI and for agents: the buttons
  on a board's cards (#4526, `Slipdock.QuickActions`).

  A board's list, and adding, editing and removing one, are its owner's, as
  in the board's settings. A card's own buttons, and running one on it, are
  for whoever can change the card, as on the card's top line.

  A button is added from `source`, a sentence the server's model turns into
  conditions and actions (the web app's way, needing the person's AI model),
  or from `spec`, the conditions and actions written out (the automations'
  vocabulary less `runner`, see `GET /api/automations/vocabulary`), kept as
  given with no model: the way for a program. `columns` are the lists whose
  cards show it, by name or id; none (or `[]`) for every list.
  """
  use SlipdockWeb, :controller

  alias Slipdock.QuickActions
  alias SlipdockWeb.API.{Authorize, CardWrites}
  alias SlipdockWeb.API.JSON, as: V

  action_fallback SlipdockWeb.API.FallbackController

  def index(conn, %{"board" => ref}) do
    with {:ok, board} <- Authorize.fetch_board(conn, ref, :owner) do
      json(conn, %{quick_actions: Enum.map(QuickActions.list(board.id), &V.quick_action/1)})
    end
  end

  def create(conn, %{"board" => ref} = params) do
    with {:ok, board} <- Authorize.fetch_board(conn, ref, :owner),
         {:ok, attrs} <- attrs(board, params),
         {:ok, action} <-
           unprocessable(QuickActions.create(board, attrs, created_by: user(conn))) do
      conn |> put_status(:created) |> json(%{quick_action: V.quick_action(action)})
    end
  end

  def update(conn, %{"board" => ref, "id" => id} = params) do
    with {:ok, board} <- Authorize.fetch_board(conn, ref, :owner),
         {:ok, action} <- find(board.id, id),
         {:ok, attrs} <- attrs(board, params),
         {:ok, action} <-
           unprocessable(QuickActions.update(action, attrs, created_by: user(conn))) do
      json(conn, %{quick_action: V.quick_action(action)})
    end
  end

  def delete(conn, %{"board" => ref, "id" => id}) do
    with {:ok, board} <- Authorize.fetch_board(conn, ref, :owner),
         {:ok, action} <- find(board.id, id),
         {:ok, _} <- QuickActions.delete(action) do
      json(conn, %{ok: true})
    end
  end

  @doc "The buttons the card shows: its board's, for the list it is in."
  def for_card(conn, %{"id" => id}) do
    with {:ok, card} <- CardWrites.fetch_card(id),
         :ok <- Authorize.card(conn, card, :write) do
      json(conn, %{
        card_id: card.id,
        quick_actions: Enum.map(QuickActions.for_card(card), &V.quick_action/1)
      })
    end
  end

  @doc """
  Runs one of the card's buttons (by id or label) on it. `ran` is false,
  with the reason, when the card doesn't meet the button's conditions;
  otherwise `results` has one line per action, and `ok` says whether they
  all worked.
  """
  def run(conn, %{"id" => id, "action" => ref}) do
    with {:ok, card} <- CardWrites.fetch_card(id),
         :ok <- Authorize.card(conn, card, :write),
         {:ok, action} <- find(card.board_id, ref) do
      case QuickActions.run(action, card) do
        {tag, _} = result when tag in [:ok, :skipped] ->
          json(conn, V.quick_action_run(action, card, result))

        {:error, message} when is_binary(message) ->
          {:error, :unprocessable_entity, message}

        refused ->
          refused
      end
    end
  end

  ## Helpers ------------------------------------------------------------------

  defp find(board_id, ref) do
    case QuickActions.find(board_id, ref) do
      nil -> {:error, :not_found, "quick action"}
      action -> {:ok, action}
    end
  end

  # The body as `Slipdock.QuickActions` takes it: `columns` (names or ids)
  # turned into the board's list ids, and `null` sent for a list of lists
  # read as every list.
  defp attrs(board, params) do
    attrs = Map.take(params, ~w(label source spec close_after))

    case Map.fetch(params, "columns") do
      :error ->
        {:ok, attrs}

      {:ok, refs} ->
        with {:ok, ids} <- unprocessable(QuickActions.column_ids(board, refs)),
             do: {:ok, Map.put(attrs, "column_ids", ids)}
    end
  end

  defp unprocessable({:error, message}) when is_binary(message),
    do: {:error, :unprocessable_entity, message}

  defp unprocessable(other), do: other

  defp user(conn), do: conn.assigns.current_user
end

defmodule SlipdockWeb.MCP.Tools.QuickActions do
  @moduledoc """
  A card's quick actions (#4527), the buttons on its top line (#4526): with
  no `run`, the ones the card shows, as `GET /api/cards/:id/quick-actions`
  gives them; with `run` (an id or a label), runs that one on the card as a
  click does, answering as `POST …/quick-actions/:action/run`. Both need
  write on the card, as the buttons do in the web app.

  Defining buttons stays with the board's owner, in the web app, the API or
  the CLI: it is rare, and a tool for it would load its description into
  every session.
  """
  @behaviour SlipdockWeb.MCP.Tool

  alias Slipdock.QuickActions
  alias SlipdockWeb.API.{Authorize, CardWrites}
  alias SlipdockWeb.API.JSON, as: V
  alias SlipdockWeb.MCP.Args

  @impl true
  def name, do: "quick_actions"

  @impl true
  def title, do: "List or run a card's quick actions"

  @impl true
  def description,
    do:
      "A card's quick actions, the buttons its board's owner set up: each one's label and " <>
        "what it does. run (an id or label) runs that one on the card as a click does. " <>
        "Needs write on the card."

  @impl true
  def input_schema do
    %{
      type: "object",
      properties: %{
        card: %{type: "string", description: "Card number, like 129."},
        run: %{
          type: "string",
          description: "Run this quick action (id or label) on the card; leave out to list them."
        }
      },
      required: ["card"],
      additionalProperties: false
    }
  end

  @impl true
  def read_only?, do: false

  @impl true
  def writes?(args), do: match?({:ok, ref} when is_binary(ref), Args.optional(args, "run"))

  @impl true
  def call(args, context) do
    auth = Args.auth(context)

    with {:ok, id} <- Args.id(args, "card"),
         {:ok, ref} <- Args.optional(args, "run"),
         {:ok, card} <- Args.refusal(CardWrites.fetch_card(id)),
         :ok <- Args.refusal(Authorize.card(auth, card, :write)) do
      if ref, do: run(card, ref), else: list(card)
    end
  end

  defp list(card) do
    {:ok,
     %{card_id: card.id, quick_actions: Enum.map(QuickActions.for_card(card), &V.quick_action/1)}}
  end

  defp run(card, ref) do
    case QuickActions.find(card.board_id, ref) do
      nil ->
        {:error, "card #{card.id} has no quick action “#{ref}”: #{names(card)}"}

      action ->
        case QuickActions.run(action, card) do
          {tag, _} = result when tag in [:ok, :skipped] ->
            {:ok, V.quick_action_run(action, card, result)}

          refused ->
            Args.refusal(refused)
        end
    end
  end

  defp names(card) do
    case QuickActions.for_card(card) do
      [] -> "it shows none"
      actions -> "it shows " <> Enum.map_join(actions, ", ", &"#{&1.id} “#{&1.label}”")
    end
  end
end

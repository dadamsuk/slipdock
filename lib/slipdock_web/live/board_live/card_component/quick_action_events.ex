defmodule SlipdockWeb.BoardLive.CardComponent.QuickActionEvents do
  @moduledoc """
  The card panel's quick actions (#4526): a click on one of the buttons on
  the card's top line runs it on the card, with no confirmation, and closes
  the card afterwards when the button says to, as the close x does.

  `BoardLive.CardComponent.handle_event/3` hands this over once it has
  decided the reader may change the card; `Slipdock.QuickActions.run/2`
  asks again, and checks the button is one this card shows.
  """
  use SlipdockWeb.WikiLive.Events

  import SlipdockWeb.BoardLive.Helpers, only: [notice: 3]

  alias Slipdock.QuickActions
  alias Slipdock.QuickActions.QuickAction
  alias SlipdockWeb.BoardLive.CardComponent.State

  def handle_event("run_quick_action", %{"id" => id}, socket) do
    card = socket.assigns.card

    case Enum.find(QuickActions.for_card(card), &(to_string(&1.id) == to_string(id))) do
      nil ->
        {:noreply, notice(socket, :error, "That quick action isn't on this card any more.")}

      action ->
        {:noreply, ran(socket, action, QuickActions.run(action, card))}
    end
  end

  defp ran(socket, action, {:ok, results}) do
    send(self(), :reload_board)

    case for({:error, reason} <- results, do: reason) do
      [] when action.close_after ->
        close(socket)

      [] ->
        socket |> State.reload() |> notice(:info, "Done: “#{action.label}”.")

      failures ->
        socket
        |> State.reload()
        |> notice(:error, "“#{action.label}” didn't all work: #{Enum.join(failures, "; ")}")
    end
  end

  defp ran(socket, action, {:skipped, _conditions}) do
    notice(
      socket,
      :info,
      "“#{action.label}” did nothing: this card doesn't meet its conditions " <>
        "(#{QuickAction.summary(action)})"
    )
  end

  defp ran(socket, _action, {:error, reason}), do: notice(socket, :error, to_string(reason))

  # As the close x does: back to the board, or wherever the card was opened from.
  defp close(%{assigns: %{close_navigate: true, close_path: path}} = socket),
    do: push_navigate(socket, to: path)

  defp close(%{assigns: %{close_path: path}} = socket), do: push_patch(socket, to: path)
end

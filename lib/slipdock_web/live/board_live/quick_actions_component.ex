defmodule SlipdockWeb.BoardLive.QuickActionsComponent do
  @moduledoc """
  Board settings' Quick actions tab (#4526): the buttons that show on the
  top line of an open card. Each is a label, a sentence saying what it does
  (turned into actions by the model when saved, as an automation's is), the
  lists whose cards show it (none ticked: every list) and whether clicking
  it closes the card afterwards.

  Owns its state, its events and its authorisation: every event is refused
  unless the reader owns the board, worked out from the board it is given,
  and a button named by id is only ever one of this board's. What an action
  says is a `#quick-actions-notice` callout at the tab's top (UX-29).
  """
  use SlipdockWeb, :live_component

  alias SlipdockWeb.LiveAccess

  import SlipdockWeb.BoardLive.Helpers, only: [notice: 3, clear_notice: 1]

  alias Slipdock.{Access, QuickActions}
  alias Slipdock.QuickActions.QuickAction

  @events ~w(new_quick edit_quick cancel_quick change_quick save_quick delete_quick)

  @doc false
  # For the test that every `handle_event/3` clause is in the list.
  def events, do: @events

  @blank %{"label" => "", "source" => "", "column_ids" => [], "close_after" => false}

  @impl true
  def mount(socket) do
    {:ok,
     assign(socket,
       actions: nil,
       editing: nil,
       draft: @blank,
       error: nil,
       busy: false,
       panel_notice: nil
     )}
  end

  @impl true
  def update(%{board: board, current_user: user}, socket) do
    socket =
      assign(socket,
        board: board,
        current_user: user,
        can_manage: Access.board_permission(user, board) == :owner
      )

    socket =
      if is_nil(socket.assigns.actions) and socket.assigns.can_manage,
        do: assign_actions(socket),
        else: socket

    {:ok, socket}
  end

  ## Events ------------------------------------------------------------------

  use SlipdockWeb.BoardLive.PanelGuard,
    events: @events,
    access: &LiveAccess.refresh_owner/1,
    prepare: &clear_notice/1,
    refusals: [{:can_manage, false, :all, :owner}],
    say: &say/2

  # A refusal in the tab's own callout (UX-29), even to a reader who no
  # longer owns the board: the board reloads without the settings then.
  defp say(socket, message), do: notice(socket, :error, message)

  defp event("new_quick", _params, socket),
    do: {:noreply, assign(socket, editing: :new, draft: @blank, error: nil)}

  defp event("edit_quick", %{"id" => id}, socket) do
    case QuickActions.get(socket.assigns.board.id, id) do
      nil ->
        {:noreply, socket}

      action ->
        {:noreply,
         assign(socket,
           editing: action.id,
           error: nil,
           draft: %{
             "label" => action.label,
             "source" => action.source,
             "column_ids" => Enum.map(action.column_ids, &to_string/1),
             "close_after" => action.close_after
           }
         )}
    end
  end

  defp event("cancel_quick", _params, socket),
    do: {:noreply, assign(socket, editing: nil, draft: @blank, error: nil)}

  defp event("change_quick", %{"quick" => params}, socket),
    do: {:noreply, assign(socket, draft: draft(params))}

  # Saving asks the model to read the sentence (when it is new or changed),
  # which takes a second or two: the form keeps what was typed meanwhile.
  defp event("save_quick", %{"quick" => params}, socket) do
    %{board: board, current_user: user, editing: editing} = socket.assigns
    draft = draft(params)

    action = if editing == :new, do: nil, else: QuickActions.get(board.id, editing)

    {:noreply,
     socket
     |> assign(busy: true, error: nil, draft: draft)
     |> start_async(
       :save,
       Slipdock.Actor.carry(fn ->
         case {editing, action} do
           {:new, _} -> QuickActions.create(board, draft, created_by: user)
           {_, nil} -> {:error, "That quick action has gone."}
           {_, action} -> QuickActions.update(action, draft, created_by: user)
         end
       end)
     )}
  end

  defp event("delete_quick", %{"id" => id}, socket) do
    case QuickActions.get(socket.assigns.board.id, id) do
      nil ->
        {:noreply, socket}

      action ->
        case QuickActions.delete(action) do
          {:ok, _} ->
            {:noreply,
             socket
             |> assign(editing: nil, draft: @blank)
             |> assign_actions()
             |> notice(:info, "Removed the “#{action.label}” button.")}

          {:error, reason} ->
            {:noreply, notice(socket, :error, "Couldn't remove it: #{reason}")}
        end
    end
  end

  @impl true
  def handle_async(:save, {:ok, {:ok, %QuickAction{} = action}}, socket) do
    {:noreply,
     socket
     |> assign(busy: false, editing: nil, draft: @blank, error: nil)
     |> assign_actions()
     |> notice(:info, "Saved “#{action.label}”: #{QuickAction.summary(action)}")}
  end

  def handle_async(:save, {:ok, {:error, message}}, socket),
    do: {:noreply, assign(socket, busy: false, error: to_string(message))}

  def handle_async(:save, {:exit, reason}, socket),
    do: {:noreply, assign(socket, busy: false, error: "Saving failed: #{inspect(reason)}")}

  defp draft(params) do
    %{
      "label" => params["label"] || "",
      "source" => params["source"] || "",
      "column_ids" => params["column_ids"] |> List.wrap() |> Enum.reject(&(&1 == "")),
      "close_after" => Enum.member?(["true", "on", true], params["close_after"])
    }
  end

  defp assign_actions(socket),
    do: assign(socket, actions: QuickActions.list(socket.assigns.board.id))

  defp list_names(%QuickAction{column_ids: []}, _columns), do: "Every list"

  defp list_names(%QuickAction{column_ids: ids}, columns) do
    case columns |> Enum.filter(&Enum.member?(ids, &1.id)) |> Enum.map(& &1.name) do
      [] -> "No list (its lists have gone)"
      names -> Enum.join(names, ", ")
    end
  end

  ## Rendering ----------------------------------------------------------------

  @impl true
  def render(assigns) do
    ~H"""
    <div id="quick-actions" class="space-y-4">
      <%!-- Its own id: the settings panel's `#panel-notice` may show too. --%>
      <.callout :if={@panel_notice} id="quick-actions-notice" kind={elem(@panel_notice, 0)}>
        {elem(@panel_notice, 1)}
      </.callout>
      <p class="text-sm text-base-content/70">
        Buttons on the top line of an open card. Say what each does in a sentence,
        such as “Move to Done if not assigned”: it runs on the card when the button
        is clicked, with no confirmation.
      </p>
      <ul :if={@actions not in [nil, []]} id="quick-action-list" class="divide-y divide-base-300">
        <li
          :for={action <- @actions}
          id={"quick-action-#{action.id}"}
          class="flex items-start justify-between gap-3 py-2"
        >
          <div class="min-w-0 space-y-0.5">
            <div class="font-medium">{action.label}</div>
            <div class="text-sm text-base-content/70">{QuickAction.summary(action)}</div>
            <div class="text-xs text-base-content/60">
              {list_names(action, @board.columns)}
              <span :if={action.close_after}>· closes the card</span>
            </div>
          </div>
          <div class="flex shrink-0 gap-1">
            <button
              type="button"
              id={"quick-action-edit-#{action.id}"}
              class="btn btn-ghost btn-xs"
              phx-click="edit_quick"
              phx-value-id={action.id}
              phx-target={@myself}
            >
              Edit
            </button>
            <button
              type="button"
              id={"quick-action-delete-#{action.id}"}
              class="btn btn-ghost btn-error btn-xs"
              phx-click="delete_quick"
              phx-value-id={action.id}
              phx-target={@myself}
              data-confirm={"Remove the “#{action.label}” button?"}
            >
              Remove
            </button>
          </div>
        </li>
      </ul>
      <p :if={@actions == []} id="quick-actions-empty" class="text-sm text-base-content/60">
        No quick actions yet.
      </p>
      <button
        :if={is_nil(@editing)}
        type="button"
        id="quick-action-new"
        class="btn btn-sm"
        phx-click="new_quick"
        phx-target={@myself}
      >
        <.icon name="hero-plus" class="size-4" /> Add a quick action
      </button>
      <form
        :if={@editing}
        id="quick-action-form"
        class="space-y-3 rounded-box border border-base-300 p-4"
        phx-change="change_quick"
        phx-submit="save_quick"
        phx-target={@myself}
      >
        <label class="block space-y-1">
          <span class="field-label">Label</span>
          <input
            type="text"
            name="quick[label]"
            id="quick-action-label"
            value={@draft["label"]}
            maxlength={QuickAction.max_label()}
            required
            class="input field w-full"
          />
        </label>
        <label class="block space-y-1">
          <span class="field-label">What it does</span>
          <textarea
            name="quick[source]"
            id="quick-action-source"
            rows="2"
            required
            placeholder="Move to the Done list if not assigned"
            class="textarea field w-full"
          >{@draft["source"]}</textarea>
        </label>
        <fieldset class="space-y-1">
          <legend class="text-sm font-medium">Show on cards in</legend>
          <p class="text-xs text-base-content/60">Tick none for every list.</p>
          <input type="hidden" name="quick[column_ids][]" value="" />
          <div class="flex flex-wrap gap-x-4 gap-y-1">
            <label :for={column <- @board.columns} class="flex items-center gap-1.5 text-sm">
              <input
                type="checkbox"
                name="quick[column_ids][]"
                value={column.id}
                id={"quick-action-column-#{column.id}"}
                checked={to_string(column.id) in @draft["column_ids"]}
                class="checkbox"
              />
              {column.name}
            </label>
          </div>
        </fieldset>
        <label class="flex items-center gap-2 text-sm">
          <input type="hidden" name="quick[close_after]" value="false" />
          <input
            type="checkbox"
            name="quick[close_after]"
            value="true"
            id="quick-action-close-after"
            checked={@draft["close_after"]}
            class="checkbox"
          /> Close the card after executing
        </label>
        <.callout :if={@error} kind={:error} id="quick-action-error">{@error}</.callout>
        <div class="flex justify-end gap-2">
          <button
            type="button"
            class="btn btn-ghost btn-sm"
            phx-click="cancel_quick"
            phx-target={@myself}
          >
            Cancel
          </button>
          <button type="submit" class="btn btn-primary btn-sm" disabled={@busy}>
            {if @busy, do: "Saving…", else: "Save"}
          </button>
        </div>
      </form>
    </div>
    """
  end
end

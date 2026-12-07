defmodule SlipdockWeb.BoardLive.SettingsComponent do
  @moduledoc """
  The board's settings panel: name, code, colour and kind; custom fields and
  their presets; milestones; who the board is shared with; saving it as a
  template; archiving and deleting it.

  Only the board's owner gets this panel, and the component decides that for
  itself from the board it is given: every event is refused otherwise. A
  field, milestone or grant named by id is only ever one of this board's.

  It is split into tabs (`tabs/0`), and `?tab=<key>` on the settings URL
  opens on one of them. Every tab is drawn and the others hidden, so the
  board's form, which spans General and Features, keeps what was typed.

  What an action says (a refusal, a result) is a `#panel-notice` callout at
  the panel's top, never a flash (UX-29, #3131); the next action takes it
  away. Deleting and archiving the board leave it for the boards page, and
  a reader who no longer owns the board loses the panel as the board
  reloads, so those say so with a flash.
  """
  use SlipdockWeb, :live_component

  alias SlipdockWeb.LiveAccess

  import SlipdockWeb.SlipdockComponents
  import SlipdockWeb.SprintPlanComponents, only: [parse_sources: 2]
  import SlipdockWeb.BoardLive.Helpers
  import SlipdockWeb.ItemComponents, only: [panel_notice: 1]

  alias Slipdock.{Access, Boards, Fields, Gardener, Hotkeys, Sprints}
  alias Slipdock.Boards.{Board, FieldDefinition}
  alias SlipdockWeb.BoardLive.SettingsComponent.Panels
  alias SlipdockWeb.BoardLive.Sharing

  @events ~w(validate_board save_board set_board_color edit_field delete_field toggle_field_sum
    toggle_field_on_cards toggle_field_several confirm_field_single cancel_field_single
    install_preset add_milestone delete_milestone delete_board archive_board unarchive_board
    save_as_template share revoke_grant set_sprint_sources set_gardening deploy_setup
    deploy_prompt settings_tab)

  @doc false
  # For the test that every `handle_event/3` clause is in the list.
  def events, do: @events

  @tabs [
    {"general", "General", "hero-adjustments-horizontal"},
    {"features", "Features", "hero-squares-plus"},
    {"planning", "Planning", "hero-calendar-days"},
    {"fields", "Fields", "hero-table-cells"},
    {"deploys", "Deploys", "hero-rocket-launch"},
    {"gardening", "Gardening", "hero-sparkles"},
    {"quick", "Quick actions", "hero-bolt"},
    {"sharing", "Sharing", "hero-user-group"},
    {"manage", "Manage", "hero-archive-box"}
  ]
  @tab_keys Enum.map(@tabs, &elem(&1, 0))

  @doc "The tabs, as `{key, label, icon}`, in the order they are shown."
  def tabs, do: @tabs

  # A tab there is no such thing as opens the first.
  defp tab(key) when key in @tab_keys, do: key
  defp tab(_), do: "general"

  @impl true
  def mount(socket),
    do:
      {:ok,
       assign(socket,
         board_form: nil,
         tab: "general",
         url_tab: nil,
         form_key: 0,
         share_key: 0,
         hotkey: nil,
         hotkeys: [],
         # "Track deployments" (#1134): what was generated (the token shown
         # this once), the prompt asked for, and the first deploy arriving.
         deploy_setup: nil,
         deploy_prompt: nil,
         deploy_arrived: nil,
         panel_notice: nil,
         # The choice field whose Allow several is being switched off while
         # cards hold several: it asks before keeping the first (#3611).
         several_confirm: nil,
         # The field open in the Fields tab's editor (#3647), by id.
         editing_field: nil
       )}

  # A deploy arrived on this board while the panel is open (the board page
  # forwards it): the wizard turns green.
  @impl true
  def update(%{deployment_arrived: deployment}, socket),
    do: {:ok, assign(socket, deploy_arrived: deployment)}

  # The Fields tab's editors (#3647) say when they have saved or been
  # cancelled. The board reloads by itself as the tree changes.
  def update(%{field_editor: {_editor, {:saved, field}}}, socket) do
    verb = if socket.assigns.editing_field == field.id, do: "Saved", else: "Added"

    {:ok,
     socket
     |> assign(editing_field: nil)
     |> notice(:info, "#{verb} the field “#{field.name}”.")}
  end

  def update(%{field_editor: {_editor, :cancelled}}, socket),
    do: {:ok, assign(socket, editing_field: nil)}

  def update(%{board: board, current_user: user} = assigns, socket) do
    can_manage = Access.board_permission(user, board) == :owner

    socket =
      assign(socket,
        board: board,
        current_user: user,
        groups: assigns.groups,
        close_path: assigns.close_path,
        can_manage: can_manage,
        grants: if(can_manage, do: Access.list_grants(board), else: []),
        # Where a sprint board's sprints are planned from (see Sprints.sources/2).
        source_choices:
          if(can_manage and Board.sprints?(board),
            do: Sprints.source_choices(user, board),
            else: []
          )
      )

    # The form is made once, when the panel opens; the board changing
    # underneath (somebody else's edit) doesn't throw away what is typed.
    socket =
      if socket.assigns.board_form,
        do: socket,
        else:
          assign(socket,
            board_form: to_form(Boards.change_board(board)),
            hotkey: Hotkeys.get(user, board),
            hotkeys: Hotkeys.list(user)
          )

    {:ok, open_tab(socket, assigns[:tab])}
  end

  # `?tab=` chooses the tab when the panel opens, and again whenever the URL
  # names a different one; a board update in between leaves the tab alone.
  defp open_tab(%{assigns: %{url_tab: tab}} = socket, tab), do: socket
  defp open_tab(socket, tab), do: assign(socket, tab: tab(tab), url_tab: tab)

  # Who owns the board is read again before the guard (#2998): `update/2`
  # runs only when the board hands the panel something new.
  use SlipdockWeb.BoardLive.PanelGuard,
    events: @events,
    access: &LiveAccess.refresh_owner/1,
    prepare: &clear_notice/1,
    refusals: [{:can_manage, false, :all, :owner}],
    say: &say/2

  # A refusal in the panel's callout (UX-29), but for one to a reader who no
  # longer owns the board: `refresh_owner/1` has told the board, which
  # reloads without this panel, so there is no panel left to say it in.
  defp say(%{assigns: %{can_manage: false}} = socket, message),
    do: flash(socket, :error, message)

  defp say(socket, message), do: notice(socket, :error, message)

  # Sharing the board. Who it is shared with decides who can be put on its
  # cards, so the board is told to look again.
  defp event("share", %{"level" => _} = params, socket) do
    %{board: board, groups: groups, current_user: user} = socket.assigns

    case Sharing.share(board, params, groups, user) do
      {:ok, _} ->
        send(self(), :refresh_assignable)

        {:noreply,
         socket |> update(:share_key, &(&1 + 1)) |> assign(grants: Access.list_grants(board))}

      {:error, message} ->
        {:noreply, notice(socket, :error, message)}
    end
  end

  defp event("revoke_grant", %{"id" => id}, socket) do
    board = socket.assigns.board

    case Sharing.revoke(id, board) do
      {:ok, _} ->
        send(self(), :refresh_assignable)
        {:noreply, assign(socket, grants: Access.list_grants(board))}

      _ ->
        {:noreply, notice(socket, :error, "Couldn't remove that access.")}
    end
  end

  defp event("settings_tab", params, socket),
    do: {:noreply, assign(socket, tab: tab(params["tab"]))}

  defp event("save_as_template", _, socket) do
    board = socket.assigns.board

    case Boards.Templates.create_template(
           socket.assigns.current_user,
           Boards.Templates.template_attrs_from_board(board)
         ) do
      {:ok, template} ->
        {:noreply,
         notice(
           socket,
           :info,
           "Saved the lists of this board as the “#{template.name}” template."
         )}

      {:error, cs} ->
        {:noreply,
         notice(
           socket,
           :error,
           "Couldn't save a template: name #{error_text(cs.errors[:name] || {"is invalid", []})}."
         )}
    end
  end

  # Gardening (W-1807): each check on or off, and its thresholds. A change
  # to one check is saved as it is made.
  defp event("set_gardening", %{"gardening" => params}, socket) do
    result =
      Enum.reduce_while(params, {:ok, socket.assigns.board}, fn {key, attrs}, {:ok, board} ->
        case Gardener.check(key) do
          nil ->
            {:cont, {:ok, board}}

          check ->
            case Gardener.Settings.put(board, check, attrs) do
              {:ok, saved} -> {:cont, {:ok, %{board | gardening: saved.gardening}}}
              {:error, message} -> {:halt, {:error, "#{check.label()}: #{message}"}}
            end
        end
      end)

    case result do
      {:ok, board} -> {:noreply, assign(socket, board: board)}
      {:error, message} -> {:noreply, notice(socket, :error, message)}
    end
  end

  defp event("set_gardening", _params, socket), do: {:noreply, socket}

  # Turns delivery metrics on, issues the deploy token and shows what to
  # paste (`Slipdock.Deployments.Setup`), then waits for the first deploy.
  defp event("deploy_setup", %{"do" => "prompt"} = params, socket),
    do: event("deploy_prompt", params, socket)

  defp event("deploy_setup", %{"deploy" => answers}, socket) do
    base_url = Slipdock.Automations.Runner.base_url()

    case Slipdock.Deployments.Setup.connect(socket.assigns.board, answers, base_url) do
      {:ok, board, generated} ->
        {:noreply,
         assign(socket,
           board: board,
           deploy_setup: generated,
           deploy_prompt: nil,
           deploy_arrived: nil,
           board_form: to_form(Boards.change_board(board))
         )}

      {:error, message} when is_binary(message) ->
        {:noreply, notice(socket, :error, message)}

      {:error, _} ->
        {:noreply, notice(socket, :error, "Couldn't set deploys up.")}
    end
  end

  # The paste-into-Claude-Code prompt, which changes nothing.
  defp event("deploy_prompt", %{"deploy" => answers}, socket) do
    alias Slipdock.Deployments.Setup

    case Setup.normalise(answers) do
      {:ok, a} ->
        prompt =
          Setup.prompt(a, %{
            board: socket.assigns.board,
            base_url: Slipdock.Automations.Runner.base_url()
          })

        {:noreply, assign(socket, deploy_prompt: prompt)}

      {:error, message} ->
        {:noreply, notice(socket, :error, message)}
    end
  end

  defp event("validate_board", %{"board" => params}, socket) do
    board = socket.assigns.board
    params = suggest_board_code(params, board)
    cs = board |> Boards.change_board(params) |> Map.put(:action, :validate)
    {:noreply, assign(socket, board_form: to_form(cs)) |> keep_hotkey(params)}
  end

  # The hotkey rides in the same form but is the owner's own, not the board's
  # (see Slipdock.Hotkeys), so it is saved alongside rather than through the
  # board's changeset.
  defp event("save_board", %{"board" => params} = all, socket) do
    %{board: board, current_user: user} = socket.assigns

    with {:ok, _} <- Boards.update_board(board, params),
         {:ok, _} <- put_hotkey(user, board, all) do
      {:noreply, push_patch(socket, to: socket.assigns.close_path)}
    else
      {:error, %Ecto.Changeset{} = cs} -> {:noreply, assign(socket, board_form: to_form(cs))}
      {:error, message} -> {:noreply, notice(socket, :error, "Hotkey #{message}.")}
    end
  end

  # Saved as they are ticked, like the colour.
  defp event("set_sprint_sources", params, socket) do
    %{board: board, current_user: user, source_choices: choices} = socket.assigns
    parsed = parse_sources(params["sources"], choices)

    case Sprints.put_sources(board, user, parsed) do
      {:ok, board} -> {:noreply, assign(socket, board: board)}
      {:error, message} -> {:noreply, notice(socket, :error, message)}
    end
  end

  defp event("set_board_color", %{"color" => color}, socket) do
    {:ok, _} = Boards.update_board(socket.assigns.board, %{"color" => color})
    {:noreply, socket}
  end

  # A field opens in the Fields tab's editor; the same again closes it.
  defp event("edit_field", %{"id" => id}, socket) do
    editing =
      case Fields.get_board_field(root_id(socket), id) do
        %FieldDefinition{id: id} when id != socket.assigns.editing_field -> id
        _ -> nil
      end

    {:noreply, assign(socket, editing_field: editing)}
  end

  defp event("delete_field", %{"id" => id}, socket) do
    if field = Fields.get_board_field(root_id(socket), id) do
      {:ok, _} = Fields.delete_field(field)
    end

    {:noreply, socket}
  end

  defp event("toggle_field_sum", %{"id" => id}, socket) do
    if field = Fields.get_board_field(root_id(socket), id) do
      {:ok, _} = Fields.update_field(field, %{"sum" => not field.sum})
    end

    {:noreply, socket}
  end

  defp event("toggle_field_on_cards", %{"id" => id}, socket) do
    if field = Fields.get_board_field(root_id(socket), id) do
      {:ok, _} = Fields.update_field(field, %{"show_on_cards" => not field.show_on_cards})
    end

    {:noreply, socket}
  end

  # Allow several on a choice field (#3611). Switched off while some card
  # holds several, it asks first (`several_confirm`); confirmed, each keeps
  # its first option.
  defp event("toggle_field_several", %{"id" => id}, socket) do
    case Fields.get_board_field(root_id(socket), id) do
      %FieldDefinition{kind: "select"} = field ->
        several? = FieldDefinition.several?(field)

        if several? and Fields.several_held?(field) do
          {:noreply, assign(socket, several_confirm: field.id)}
        else
          {:ok, _} = Fields.update_field(field, %{"config" => put_several(field, not several?)})
          {:noreply, assign(socket, several_confirm: nil)}
        end

      _ ->
        {:noreply, socket}
    end
  end

  defp event("confirm_field_single", %{"id" => id}, socket) do
    if field = Fields.get_board_field(root_id(socket), id) do
      {:ok, _} = Fields.update_field(field, %{"config" => put_several(field, false)})
    end

    {:noreply,
     socket
     |> assign(several_confirm: nil)
     |> notice(:info, "Each card keeps its first option.")}
  end

  defp event("cancel_field_single", _, socket),
    do: {:noreply, assign(socket, several_confirm: nil)}

  defp event("install_preset", %{"key" => key}, socket) do
    case Fields.install_preset(socket.assigns.board, key) do
      {:ok, _} ->
        {:noreply, notice(socket, :info, "Preset added. Fill the inputs on each card.")}

      {:error, _} ->
        {:noreply, notice(socket, :error, "Unknown preset.")}
    end
  end

  defp event("add_milestone", params, socket) do
    case Boards.Milestones.create_milestone(
           socket.assigns.board,
           Map.take(params, ~w(name date color))
         ) do
      {:ok, _} ->
        {:noreply, update(socket, :form_key, &(&1 + 1))}

      {:error, _cs} ->
        {:noreply, notice(socket, :error, "A milestone needs a name and a date.")}
    end
  end

  defp event("delete_milestone", %{"id" => id}, socket) do
    if milestone = Boards.Milestones.get_board_milestone(root_id(socket), id) do
      {:ok, _} = Boards.Milestones.delete_milestone(milestone)
    end

    {:noreply, socket}
  end

  defp event("delete_board", _, socket) do
    {:ok, _} = Boards.delete_board(socket.assigns.board)
    {:noreply, socket |> put_flash(:info, "Board deleted.") |> push_navigate(to: ~p"/")}
  end

  defp event("archive_board", _, socket) do
    case Boards.Arrangement.archive_board(socket.assigns.board) do
      {:ok, board} ->
        {:noreply,
         socket
         |> put_flash(:info, "“#{board.name}” archived. Find it under Archived on your boards.")
         |> push_navigate(to: ~p"/")}

      {:error, :sub_board} ->
        {:noreply, notice(socket, :error, "Subcard boards go away with their card.")}
    end
  end

  defp event("unarchive_board", _, socket) do
    case Boards.Arrangement.unarchive_board(socket.assigns.board) do
      {:ok, board} ->
        send(self(), :reload_board)
        {:noreply, socket |> assign(board: board) |> notice(:info, "Board restored.")}

      {:error, refused} ->
        {:noreply, notice(socket, :error, Slipdock.Quota.refusal_message(refused))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id="board-settings">
      <.settings_modal
        form_key={@form_key}
        several_confirm={@several_confirm}
        editing_field={@editing_field}
        board={@board}
        form={@board_form}
        close_path={@close_path}
        grants={@grants}
        groups={@groups}
        share_key={@share_key}
        source_choices={@source_choices}
        can_manage={@can_manage}
        hotkey={@hotkey}
        hotkeys={@hotkeys}
        deploy_setup={@deploy_setup}
        deploy_prompt={@deploy_prompt}
        deploy_arrived={@deploy_arrived}
        notice={@panel_notice}
        current_user={@current_user}
        tab={@tab}
        target={@myself}
      />
    </div>
    """
  end

  # The tree's root: fields and milestones belong to it, whichever of its
  # boards the settings are open on.
  defp root_id(socket), do: Slipdock.Boards.Board.root_id(socket.assigns.board)

  defp put_several(field, on?), do: Map.put(field.config || %{}, "several", on?)

  defp put_hotkey(user, board, %{"hotkey" => value}) when is_nil(board.parent_card_id),
    do: Hotkeys.put(user, board, value)

  defp put_hotkey(_user, _board, _params), do: {:ok, nil}

  # What was picked, kept across the form's re-renders.
  defp keep_hotkey(socket, %{"hotkey" => value}) do
    case Hotkeys.parse(value) do
      {:ok, digit} -> assign(socket, hotkey: digit)
      _ -> socket
    end
  end

  defp keep_hotkey(socket, _params), do: socket

  # The digits, 1–9 then 0 as on the keyboard, each saying which of the
  # owner's other boards already has it — choosing it moves it here.
  # Emptying the code field asks for a fresh one off the name.
  defp suggest_board_code(params, board) do
    if String.trim(to_string(params["code"] || "")) == "" do
      name =
        case String.trim(to_string(params["name"] || "")) do
          "" -> board.name
          name -> name
        end

      Map.put(params, "code", Boards.suggest_code(name, board.id))
    else
      params
    end
  end

  attr :board, :any, required: true
  attr :form, :any, required: true
  attr :close_path, :string, required: true
  attr :grants, :list, required: true
  attr :groups, :list, required: true
  attr :share_key, :integer, required: true

  attr :form_key, :integer, default: 0
  attr :several_confirm, :any, default: nil
  attr :editing_field, :any, default: nil
  attr :can_manage, :boolean, default: false
  attr :source_choices, :list, default: []
  attr :hotkey, :integer, default: nil
  attr :hotkeys, :list, default: []
  attr :target, :any, required: true
  attr :tab, :string, default: "general", doc: "the tab showing; see `tabs/0`"
  attr :deploy_setup, :map, default: nil, doc: "what Track deployments generated, token and all"
  attr :deploy_prompt, :string, default: nil, doc: "the paste-into-Claude-Code prompt, when asked"
  attr :deploy_arrived, :any, default: nil, doc: "the first deploy, once it has arrived"
  attr :notice, :any, default: nil, doc: "what the last action said, `{kind, message}`"
  attr :current_user, :any, required: true

  defp settings_modal(assigns) do
    ~H"""
    <.modal id="settings-modal" on_close={JS.patch(@close_path)} size="lg">
      <div class="space-y-5 p-6">
        <h2 class="section-title">Board settings</h2>
        <.panel_notice notice={@notice} />
        <.tabs id="settings-tabs" label="Board settings" stretch>
          <:tab
            :for={{key, label, icon} <- tabs()}
            id={"settings-tab-#{key}"}
            active={@tab == key}
            icon={icon}
            controls={"settings-panel-#{key}"}
            phx-target={@target}
            phx-click="settings_tab"
            phx-value-tab={key}
          >
            {label}
          </:tab>
        </.tabs>
        <%!-- One form across General and Features. Every panel stays in the
              page and the others are only hidden, so what is typed on one
              tab is still there, and saved, from the other. --%>
        <.form
          phx-target={@target}
          for={@form}
          id="board-form"
          phx-change="validate_board"
          phx-submit="save_board"
          class="space-y-4"
        >
          <Panels.general_panel
            board={@board}
            form={@form}
            tab={@tab}
            hotkey={@hotkey}
            hotkeys={@hotkeys}
            target={@target}
          />
          <Panels.features_panel board={@board} form={@form} tab={@tab} />
          <div
            id="board-form-save"
            class={[
              "flex justify-end pt-2",
              @tab not in ~w(general features) && "hidden"
            ]}
          >
            <button type="submit" class="btn btn-primary btn-sm">Save</button>
          </div>
        </.form>
        <Panels.deploys_panel
          board={@board}
          tab={@tab}
          target={@target}
          deploy_setup={@deploy_setup}
          deploy_prompt={@deploy_prompt}
          deploy_arrived={@deploy_arrived}
        />
        <Panels.planning_panel
          board={@board}
          tab={@tab}
          target={@target}
          source_choices={@source_choices}
          form_key={@form_key}
        />
        <Panels.fields_panel
          board={@board}
          tab={@tab}
          target={@target}
          several_confirm={@several_confirm}
          editing_field={@editing_field}
        />
        <Panels.gardening_panel board={@board} tab={@tab} target={@target} />
        <div
          id="settings-panel-quick"
          role="tabpanel"
          class={["settings-column space-y-4", @tab != "quick" && "hidden"]}
        >
          <.live_component
            module={SlipdockWeb.BoardLive.QuickActionsComponent}
            id="board-quick-actions"
            board={@board}
            current_user={@current_user}
          />
        </div>
        <Panels.sharing_panel
          tab={@tab}
          grants={@grants}
          groups={@groups}
          share_key={@share_key}
          target={@target}
        />
        <Panels.manage_panel board={@board} tab={@tab} target={@target} />
      </div>
    </.modal>
    """
  end
end

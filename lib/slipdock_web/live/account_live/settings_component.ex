defmodule SlipdockWeb.AccountLive.SettingsComponent do
  @moduledoc """
  Account › Preferences — the dials: how a quick-added line is read, the model
  the AI features run on, what is on show, and the links pinned to the
  header.
  """
  use SlipdockWeb, :live_component

  import SlipdockWeb.ComponentFlash, only: [flash: 3]

  alias Slipdock.Accounts
  alias Slipdock.AI
  alias Slipdock.HeaderLinks
  alias Slipdock.QuickAdd.Capture
  alias Slipdock.Wiki.QuickNote
  alias SlipdockWeb.Params

  @impl true
  def update(assigns, socket) do
    socket = assign(socket, assigns)

    # Loaded once. The parent hands a fresh `current_user` back down after a
    # save, which must not throw away a model list or a half-edited form.
    if Map.has_key?(socket.assigns, :quick_add_form),
      do: {:ok, socket},
      else:
        {:ok,
         socket
         |> assign_quick_add(Accounts.change_quick_add(socket.assigns.current_user))
         |> assign_ai_key()
         |> assign_header_links()
         |> assign_quick_note()
         |> assign(google_drive: Slipdock.Google.status(socket.assigns.current_user))}
  end

  # The key itself is never sent to the browser — only its shape and when it
  # was set.
  defp assign_ai_key(socket) do
    user = socket.assigns.current_user
    settings = AI.Keys.settings(user)

    socket
    |> assign(
      ai: settings,
      ai_key: AI.Keys.masked(settings.api_key),
      ai_key_set_at: settings.updated_at,
      ai_key_shared?: AI.configured?(user) and not AI.Keys.own?(user),
      ai_default_endpoint: AI.default_base_url(),
      ai_default_model: AI.model()
    )
    |> assign_new(:ai_key_form_key, fn -> 0 end)
    |> assign_new(:ai_models, fn -> nil end)
    |> assign_new(:ai_models_error, fn -> nil end)
    |> assign_new(:ai_listing?, fn -> false end)
  end

  # The models an endpoint offers, split for the two pickers: anything that
  # looks like an embedding model cannot hold a conversation, and vice versa.
  defp chat_models(models), do: Enum.reject(models, & &1.embedding?)
  defp embedding_models(models), do: Enum.filter(models, & &1.embedding?)

  # A select's options: the stored value stays selectable even when the
  # endpoint no longer lists it, so saving the form does not silently change
  # a model that is merely unlisted today.
  defp model_options(models, current) do
    listed = Enum.map(models, &{&1.name, &1.id})

    if current && not Enum.member?(Enum.map(models, & &1.id), current),
      do: listed ++ [{current, current}],
      else: listed
  end

  defp quick_note_attrs(_user, ""),
    do: {:ok, %{quick_note_vault_id: nil, quick_note_folder: nil}}

  defp quick_note_attrs(user, location) do
    with [id, path] <- String.split(location, ":", parts: 2),
         id when is_integer(id) <- Params.id(id),
         {:ok, vault} <- Slipdock.Vaults.get_vault(user, id) do
      {:ok, %{quick_note_vault_id: vault.id, quick_note_folder: path}}
    else
      _ -> :error
    end
  end

  # The links pinned to the header, and what could be pinned: boards the
  # person can open and their own vaults, less what is pinned already.
  defp assign_header_links(socket) do
    user = socket.assigns.current_user
    links = HeaderLinks.list(user)
    pinned = MapSet.new(links, &{&1.kind, &1.target.id})

    boards =
      for board <- Slipdock.Access.list_boards(user),
          not MapSet.member?(pinned, {:board, board.id}),
          do: {board.name, "board:#{board.id}"}

    vaults =
      for vault <- Slipdock.Vaults.list_vaults(user),
          not MapSet.member?(pinned, {:vault, vault.id}),
          do: {"Wiki", "vault:#{vault.id}"}

    targets =
      [{"Boards", boards}, {"Wiki", vaults}] |> Enum.reject(&(elem(&1, 1) == []))

    socket
    |> assign(header_links: links, header_link_targets: targets)
    |> assign_new(:header_link_icon, fn -> hd(HeaderLinks.icons()) end)
    |> assign_new(:header_link_target, fn -> nil end)
    |> assign_new(:header_link_form_key, fn -> 0 end)
  end

  # The header is the page's, drawn from the hook's assign: tell it.
  defp header_links_changed(socket) do
    send(self(), :header_links_changed)
    assign_header_links(socket)
  end

  # The places a quick note can land, by vault. The value carries both the
  # vault and the path, as one choice.
  defp assign_quick_note(socket) do
    user = socket.assigns.current_user

    options =
      for vault <- Slipdock.Vaults.list_vaults(user) do
        places = QuickNote.places(vault, user)
        {"Your wiki", Enum.map(places, &{"/" <> &1.path, "#{vault.id}:#{&1.path}"})}
      end

    current =
      if user.quick_note_vault_id,
        do: "#{user.quick_note_vault_id}:#{user.quick_note_folder}"

    assign(socket, quick_note_options: options, quick_note_location: current)
  end

  # The quick add settings, with the lists narrowed to the chosen board's.
  defp assign_quick_add(socket, changeset) do
    user = socket.assigns.current_user
    catalogue = Capture.catalogue(user)
    board_id = Ecto.Changeset.get_field(changeset, :quick_add_board_id)

    entry =
      Enum.find(catalogue.boards, &(&1.board.id == board_id)) ||
        Enum.find(catalogue.boards, &(&1.board.id == (catalogue.default_board || %{id: nil}).id))

    columns = (entry && entry.columns) || []

    # A list from another board would silently send cards elsewhere.
    changeset =
      changeset
      |> put_default(:quick_add_board_id, entry && entry.board.id)
      |> then(fn cs ->
        case Ecto.Changeset.get_field(cs, :quick_add_column_id) do
          id when is_integer(id) ->
            if Enum.any?(columns, &(&1.id == id)),
              do: cs,
              else: put_default(cs, :quick_add_column_id, nil)

          _ ->
            put_default(
              cs,
              :quick_add_column_id,
              catalogue.default_column && catalogue.default_column.id
            )
        end
      end)

    assign(socket,
      quick_add_form: to_form(changeset),
      quick_add_boards: catalogue.boards,
      quick_add_columns: columns
    )
  end

  defp put_default(changeset, field, value),
    do: Ecto.Changeset.put_change(changeset, field, value)

  # Switching board drops the list, so the form can't keep pointing at a list
  # that lives somewhere else.
  defp board_switch(%{"quick_add_board_id" => chosen} = params, user) do
    if to_string(user.quick_add_board_id) == chosen,
      do: params,
      else: Map.put(params, "quick_add_column_id", nil)
  end

  defp board_switch(params, _user), do: params

  # A write the context refuses (`Slipdock.Policy`) is said in a flash,
  # whatever the handler made of it (`SlipdockWeb.Refusals`, #3172).
  @impl true
  def handle_event(event, params, socket) do
    SlipdockWeb.Refusals.said(
      socket,
      fn -> event(event, params, socket) end,
      &SlipdockWeb.ComponentFlash.flash(&1, :error, &2)
    )
  end

  defp event("change_quick_add", %{"user" => params}, socket) do
    user = socket.assigns.current_user
    changeset = Accounts.change_quick_add(user, board_switch(params, user))
    {:noreply, assign_quick_add(socket, changeset)}
  end

  # Display: how trees and lists name a card's folder.
  defp event("save_display", %{"display" => params}, socket) do
    case Accounts.update_display(socket.assigns.current_user, params) do
      {:ok, user} ->
        send(self(), {:current_user, user})
        {:noreply, socket |> assign(current_user: user) |> flash(:info, "Display saved.")}

      {:error, _cs} ->
        {:noreply, flash(socket, :error, "Couldn't save that.")}
    end
  end

  # How I hear that something waits on me (#2095): the alert and the email.
  defp event("save_waiting_notice", params, socket) do
    attrs = %{
      waiting_alerts: get_in(params, ["notice", "waiting_alerts"]) == "true",
      waiting_emails: get_in(params, ["notice", "waiting_emails"]) == "true"
    }

    # Both are booleans the changeset only casts, so the save can't be refused
    # (#2895: the "Couldn't save that." it had was a flash nothing could raise).
    {:ok, user} = Accounts.update_waiting_notice(socket.assigns.current_user, attrs)
    send(self(), {:current_user, user})
    {:noreply, socket |> assign(current_user: user) |> flash(:info, "Saved.")}
  end

  defp event("save_quick_add", %{"user" => params}, socket) do
    case Accounts.update_quick_add(socket.assigns.current_user, params) do
      {:ok, user} ->
        # The header's quick add box reads the page's user, so it must follow.
        send(self(), {:current_user, user})

        {:noreply,
         socket
         |> assign(current_user: user)
         |> assign_quick_add(Accounts.change_quick_add(user))
         |> flash(:info, "Quick add settings saved.")}

      {:error, cs} ->
        {:noreply, assign_quick_add(socket, cs)}
    end
  end

  defp event("save_quick_note", %{"location" => location}, socket) do
    user = socket.assigns.current_user

    case quick_note_attrs(user, location) do
      {:ok, attrs} ->
        {:ok, user} = Accounts.update_quick_note(user, attrs)
        send(self(), {:current_user, user})

        {:noreply,
         socket
         |> assign(current_user: user)
         |> assign_quick_note()
         |> flash(:info, "Quick note settings saved.")}

      :error ->
        {:noreply, flash(socket, :error, "That isn't your wiki.")}
    end
  end

  defp event("pick_header_link_icon", %{"header_link" => params}, socket),
    do:
      {:noreply,
       assign(socket, header_link_icon: params["icon"], header_link_target: params["target"])}

  defp event("add_header_link", %{"header_link" => params}, socket) do
    user = socket.assigns.current_user

    with {:ok, target} <- HeaderLinks.resolve(user, params["target"] || ""),
         {:ok, _} <- HeaderLinks.add(user, target, params["icon"]) do
      {:noreply,
       socket
       |> update(:header_link_form_key, &(&1 + 1))
       |> assign(header_link_target: nil)
       |> header_links_changed()
       |> flash(:info, "#{target.name} pinned to the header.")}
    else
      {:error, message} -> {:noreply, flash(socket, :error, "Couldn't pin that: #{message}.")}
    end
  end

  defp event("remove_header_link", %{"id" => id}, socket) do
    case Params.id(id) do
      nil ->
        {:noreply, socket}

      id ->
        HeaderLinks.remove(socket.assigns.current_user, id)
        {:noreply, header_links_changed(socket)}
    end
  end

  defp event("move_header_link", %{"id" => id, "direction" => direction}, socket)
       when direction in ["left", "right"] do
    case Params.id(id) do
      nil ->
        {:noreply, socket}

      id ->
        HeaderLinks.move(socket.assigns.current_user, id, String.to_existing_atom(direction))
        {:noreply, header_links_changed(socket)}
    end
  end

  # Saves the endpoint and, when one was typed, the key. A blank key field
  # leaves the stored key alone — it is a password box, so blank means "not
  # changing this", and the Remove button is how a key goes. A blank endpoint
  # does mean "back to the default", which is the only way to say so.
  defp event("save_ai_provider", params, socket) do
    attrs =
      %{base_url: params["base_url"] || ""}
      |> then(fn attrs ->
        case String.trim(params["api_key"] || "") do
          "" -> attrs
          key -> Map.put(attrs, :api_key, key)
        end
      end)

    case AI.Keys.put_settings(socket.assigns.current_user, attrs) do
      :ok ->
        {:noreply,
         socket
         |> assign_ai_key()
         |> update(:ai_key_form_key, &(&1 + 1))
         # The old list belonged to the old endpoint.
         |> assign(ai_models: nil, ai_models_error: nil)
         |> flash(:info, "AI settings saved.")}

      {:error, message} ->
        {:noreply, flash(socket, :error, message)}
    end
  end

  defp event("save_ai_model", params, socket) do
    attrs = %{model: params["model"] || "", embed_model: params["embed_model"] || ""}

    case AI.Keys.put_settings(socket.assigns.current_user, attrs) do
      :ok -> {:noreply, socket |> assign_ai_key() |> flash(:info, "Model saved.")}
      {:error, message} -> {:noreply, flash(socket, :error, message)}
    end
  end

  # Asks the endpoint what it can run. Off the LiveView process, since a model
  # server on the other end of a VPN takes its time, and a slow answer should
  # not hold up the rest of the page.
  defp event("list_ai_models", _, socket) do
    user = socket.assigns.current_user

    {:noreply,
     socket
     |> assign(ai_listing?: true, ai_models_error: nil)
     |> start_async(:ai_models, Slipdock.Actor.carry(fn -> AI.models(user: user) end))}
  end

  defp event("remove_ai_key", _, socket) do
    case AI.Keys.put_settings(socket.assigns.current_user, %{api_key: ""}) do
      :ok -> {:noreply, socket |> assign_ai_key() |> flash(:info, "AI key removed.")}
      {:error, message} -> {:noreply, flash(socket, :error, message)}
    end
  end

  @impl true
  def handle_async(:ai_models, {:ok, {:ok, models}}, socket) do
    {:noreply, assign(socket, ai_models: models, ai_models_error: nil, ai_listing?: false)}
  end

  def handle_async(:ai_models, {:ok, {:error, message}}, socket) do
    {:noreply, assign(socket, ai_models: nil, ai_models_error: message, ai_listing?: false)}
  end

  def handle_async(:ai_models, {:exit, reason}, socket) do
    {:noreply,
     assign(socket,
       ai_models: nil,
       ai_models_error: "Couldn't list the models (#{inspect(reason)}).",
       ai_listing?: false
     )}
  end

  # The two switches as a form (#2095), from the saved person.
  defp notice_form(user) do
    to_form(
      %{"waiting_alerts" => user.waiting_alerts, "waiting_emails" => user.waiting_emails},
      as: :notice
    )
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, notice_form: notice_form(assigns.current_user))

    ~H"""
    <div class="space-y-8">
      <.tree_names_section current_user={@current_user} myself={@myself} />

      <%!-- When something waits on me (#2095). --%>
      <.waiting_notice_section notice_form={@notice_form} myself={@myself} />

      <%!-- What a card shows (#2031): the editor is a page of its own. --%>
      <.card_views_section />

      <.header_links_section
        header_links={@header_links}
        header_link_targets={@header_link_targets}
        header_link_form_key={@header_link_form_key}
        header_link_target={@header_link_target}
        header_link_icon={@header_link_icon}
        myself={@myself}
      />

      <.quick_note_section
        quick_note_options={@quick_note_options}
        quick_note_location={@quick_note_location}
        myself={@myself}
      />

      <.quick_add_section
        quick_add_boards={@quick_add_boards}
        quick_add_form={@quick_add_form}
        quick_add_columns={@quick_add_columns}
        current_user={@current_user}
        myself={@myself}
      />

      <.desktop_notifications_section />

      <.ai_model_section
        ai={@ai}
        ai_default_endpoint={@ai_default_endpoint}
        ai_default_model={@ai_default_model}
        ai_key={@ai_key}
        ai_key_set_at={@ai_key_set_at}
        ai_key_shared?={@ai_key_shared?}
        myself={@myself}
        ai_key_form_key={@ai_key_form_key}
        ai_models={@ai_models}
        ai_listing?={@ai_listing?}
        ai_models_error={@ai_models_error}
      />

      <.google_drive status={@google_drive} />
    </div>
    """
  end

  attr :current_user, :any, required: true
  attr :myself, :any, required: true

  defp tree_names_section(assigns) do
    ~H"""
    <section
      id="tree-names-settings"
      class="rounded-2xl bg-base-100 p-6 shadow-sm ring-1 ring-base-content/10"
    >
      <h2 class="section-title">Names in trees and lists</h2>
      <p class="text-sm text-base-content/60">
        How the wiki's tree, card folders and breadcrumbs name a card's folder.
        A card with no short name always shows its title, and a name too long for its
        space is shortened on screen.
      </p>
      <form
        id="tree-names-form"
        phx-submit="save_display"
        phx-target={@myself}
        class="mt-4 space-y-2"
      >
        <.input
          type="select"
          id="tree-names"
          name="display[tree_names]"
          label="Show"
          value={@current_user.tree_names}
          options={[{"Full titles", "full"}, {"Short names", "short"}]}
        />
        <button type="submit" class="btn btn-primary btn-sm">Save</button>
      </form>
    </section>
    """
  end

  attr :notice_form, :any, required: true
  attr :myself, :any, required: true

  defp waiting_notice_section(assigns) do
    ~H"""
    <section
      id="waiting-notice-settings"
      class="rounded-2xl bg-base-100 p-6 shadow-sm ring-1 ring-base-content/10"
    >
      <h2 class="section-title">When something waits on you</h2>
      <p class="text-sm text-base-content/60">
        A question addressed to you, or a card of yours past its board's rejection limit.
        It is on My work's Waiting on you either way.
      </p>
      <.form
        for={@notice_form}
        id="waiting-notice-form"
        phx-submit="save_waiting_notice"
        phx-target={@myself}
        class="mt-4 space-y-2"
      >
        <.input
          field={@notice_form[:waiting_alerts]}
          type="checkbox"
          id="waiting-alerts"
          label="Alert me in the header"
        />
        <.input
          field={@notice_form[:waiting_emails]}
          type="checkbox"
          id="waiting-emails"
          label="Email me"
        />
        <button type="submit" class="btn btn-primary btn-sm">Save</button>
      </.form>
    </section>
    """
  end

  defp card_views_section(assigns) do
    ~H"""
    <section
      id="card-views-settings"
      class="rounded-2xl bg-base-100 p-6 shadow-sm ring-1 ring-base-content/10"
    >
      <h2 class="section-title">Card views</h2>
      <p class="text-sm text-base-content/60">
        What you see of a card, on its front and opened: for every board, one board or one
        list. Yours alone, the same in every browser.
      </p>
      <.link navigate={~p"/card-views"} id="card-views-settings-link" class="btn btn-sm mt-4">
        <.icon name="hero-rectangle-stack" class="size-4" /> Edit card views
      </.link>
    </section>
    """
  end

  attr :header_links, :any, required: true
  attr :header_link_targets, :any, required: true
  attr :header_link_form_key, :any, required: true
  attr :header_link_target, :any, required: true
  attr :header_link_icon, :any, required: true
  attr :myself, :any, required: true

  defp header_links_section(assigns) do
    ~H"""
    <section
      id="header-links-settings"
      class="rounded-2xl bg-base-100 p-6 shadow-sm ring-1 ring-base-content/10"
    >
      <h2 class="section-title">Header links</h2>
      <p class="text-sm text-base-content/60">
        Boards, and your wiki, that you go to often, pinned to the top right of every page,
        left of quick add, as the icon you choose. Up to {HeaderLinks.max()}.
      </p>
      <ul :if={@header_links != []} class="mt-4 divide-y divide-base-300/60">
        <li
          :for={{link, index} <- Enum.with_index(@header_links)}
          id={"header-link-row-#{link.id}"}
          class="flex items-center gap-3 py-2 text-sm"
        >
          <.icon
            name={Slipdock.Wiki.Icons.class(link.icon) || "hero-link"}
            class="size-5 shrink-0 text-base-content/70"
          />
          <span class="min-w-0 flex-1 truncate">
            {link.name}
            <span class="text-xs text-base-content/50">
              {if link.kind == :vault, do: "vault", else: "board"}
            </span>
          </span>
          <button
            type="button"
            class="btn btn-ghost btn-xs btn-square"
            phx-click="move_header_link"
            phx-value-id={link.id}
            phx-value-direction="left"
            phx-target={@myself}
            disabled={index == 0}
            aria-label={"Move #{link.name} left"}
            title="Move left"
          >
            <.icon name="hero-arrow-left" class="size-4" />
          </button>
          <button
            type="button"
            class="btn btn-ghost btn-xs btn-square"
            phx-click="move_header_link"
            phx-value-id={link.id}
            phx-value-direction="right"
            phx-target={@myself}
            disabled={index == length(@header_links) - 1}
            aria-label={"Move #{link.name} right"}
            title="Move right"
          >
            <.icon name="hero-arrow-right" class="size-4" />
          </button>
          <button
            type="button"
            class="btn btn-ghost btn-error btn-xs"
            phx-click="remove_header_link"
            phx-value-id={link.id}
            data-confirm={"Take #{link.name} off the header?"}
            phx-target={@myself}
          >
            Remove
          </button>
        </li>
      </ul>
      <p
        :if={@header_link_targets == [] and length(@header_links) < HeaderLinks.max()}
        class="mt-4 text-sm text-base-content/50"
      >
        Every board you have, and your wiki, is pinned already.
      </p>
      <form
        :if={@header_link_targets != [] and length(@header_links) < HeaderLinks.max()}
        id={"header-link-form-#{@header_link_form_key}"}
        phx-change="pick_header_link_icon"
        phx-submit="add_header_link"
        phx-target={@myself}
        class="mt-4 space-y-3"
      >
        <label class="block text-sm">
          <span class="field-label">Board or wiki</span>
          <select name="header_link[target]" class="select field w-full sm:w-80">
            {Phoenix.HTML.Form.options_for_select(@header_link_targets, @header_link_target)}
          </select>
        </label>
        <fieldset>
          <legend class="mb-1 text-sm font-medium">Icon</legend>
          <div class="flex flex-wrap gap-1" role="radiogroup" aria-label="Icon">
            <label
              :for={name <- HeaderLinks.icons()}
              class="btn btn-ghost btn-xs btn-square has-[:checked]:bg-primary/15 has-[:checked]:ring-1 has-[:checked]:ring-primary"
              title={String.replace(name, "-", " ")}
            >
              <input
                type="radio"
                name="header_link[icon]"
                value={name}
                checked={@header_link_icon == name}
                class="sr-only"
              />
              <.icon name={Slipdock.Wiki.Icons.class(name)} class="size-4" />
            </label>
          </div>
        </fieldset>
        <button type="submit" class="btn btn-primary btn-sm">Pin to header</button>
      </form>
    </section>
    """
  end

  attr :quick_note_options, :any, required: true
  attr :quick_note_location, :any, required: true
  attr :myself, :any, required: true

  defp quick_note_section(assigns) do
    ~H"""
    <section
      id="quick-note-settings"
      class="rounded-2xl bg-base-100 p-6 shadow-sm ring-1 ring-base-content/10"
    >
      <h2 class="section-title">Quick notes</h2>
      <p class="text-sm text-base-content/60">
        Where a note written with Shift-Alt-N goes when AI can't choose a better folder in
        your wiki.
      </p>
      <p :if={@quick_note_options == []} class="mt-4 text-sm text-base-content/50">
        Nowhere in your wiki can be written to yet.
      </p>
      <form
        :if={@quick_note_options != []}
        id="quick-note-form"
        phx-submit="save_quick_note"
        phx-target={@myself}
        class="mt-4 space-y-2"
      >
        <.input
          type="select"
          id="quick-note-location"
          name="location"
          label="Location"
          prompt="The top of my Knowledge Base"
          value={@quick_note_location}
          options={@quick_note_options}
        />
        <button type="submit" class="btn btn-primary btn-sm">Save</button>
      </form>
    </section>
    """
  end

  attr :quick_add_boards, :any, required: true
  attr :quick_add_form, :any, required: true
  attr :quick_add_columns, :any, required: true
  attr :current_user, :any, required: true
  attr :myself, :any, required: true

  defp quick_add_section(assigns) do
    ~H"""
    <section class="rounded-2xl bg-base-100 p-6 shadow-sm ring-1 ring-base-content/10">
      <h2 class="section-title">Quick add</h2>
      <p class="text-sm text-base-content/60">
        Where the header's quick add box puts a card when the line doesn't name a board
        or list of its own.
      </p>
      <p :if={@quick_add_boards == []} class="mt-4 text-sm text-base-content/50">
        You have no board you can write to yet.
      </p>
      <.form
        :if={@quick_add_boards != []}
        for={@quick_add_form}
        id="quick-add-form-settings"
        phx-change="change_quick_add"
        phx-submit="save_quick_add"
        phx-target={@myself}
        class="mt-4 space-y-2"
      >
        <div class="grid gap-3 sm:grid-cols-2">
          <.input
            field={@quick_add_form[:quick_add_board_id]}
            type="select"
            label="Board"
            options={Enum.map(@quick_add_boards, &{&1.board.name, &1.board.id})}
          />
          <.input
            field={@quick_add_form[:quick_add_column_id]}
            type="select"
            label="List"
            options={Enum.map(@quick_add_columns, &{&1.name, &1.id})}
          />
        </div>
        <.input
          field={@quick_add_form[:quick_add_ai]}
          type="checkbox"
          label="Read the line with AI"
        />
        <p class="-mt-1 text-xs text-base-content/50">
          {if AI.configured?(@current_user),
            do:
              "Plain English is turned into a card: “call the printers about banners friday, urgent” becomes a card due Friday at critical priority. Off, only the typed syntax (due: friday, #high, @dan) is read.",
            else:
              "Add an AI key below to use this; without one only the typed syntax (due: friday, #high, @dan) is read."}
        </p>
        <button type="submit" class="btn btn-primary btn-sm">Save</button>
      </.form>
    </section>
    """
  end

  defp desktop_notifications_section(assigns) do
    ~H"""
    <section
      id="desktop-notifications"
      class="rounded-2xl bg-base-100 p-6 shadow-sm ring-1 ring-base-content/10"
    >
      <h2 class="section-title">Desktop notifications</h2>
      <p class="text-sm text-base-content/60">
        A toast from your computer when a card starts waiting on you, a wait is routed to you
        or somebody @mentions you: the same things that email you, which they still do.
        They come through a Slipdock tab you have open, in the background too; with none open,
        nothing shows. Kept in this browser only, so turn it on in each one you use.
      </p>
      <%!-- Drawn and kept by the browser (`assets/js/desktop_notify.js`):
            the server never knows whether it is on. --%>
      <div
        id="desktop-notify-toggle"
        phx-hook="DesktopNotifyToggle"
        phx-update="ignore"
        class="mt-4 space-y-1"
      >
        <label for="desktop-notify-input">
          <span class="label">
            <input id="desktop-notify-input" type="checkbox" class="toggle" />
            Desktop notifications on this browser
          </span>
        </label>
        <p data-role="status" class="text-xs text-base-content/60">Off in this browser.</p>
      </div>
    </section>
    """
  end

  attr :ai, :any, required: true
  attr :ai_default_endpoint, :any, required: true
  attr :ai_default_model, :any, required: true
  attr :ai_key, :any, required: true
  attr :ai_key_set_at, :any, required: true
  attr :ai_key_shared?, :any, required: true
  attr :myself, :any, required: true
  attr :ai_key_form_key, :any, required: true
  attr :ai_models, :any, required: true
  attr :ai_listing?, :any, required: true
  attr :ai_models_error, :any, required: true

  defp ai_model_section(assigns) do
    ~H"""
    <section class="rounded-2xl bg-base-100 p-6 shadow-sm ring-1 ring-base-content/10">
      <h2 class="section-title">AI model</h2>
      <p class="text-sm text-base-content/60">
        The AI features — chat and edits, the narrative, deep search, written
        automations, quick add — need a model to talk to. Either your own <a
          href="https://openrouter.ai/keys"
          target="_blank"
          rel="noopener"
          class="link"
        >OpenRouter key</a>, billed to your OpenRouter account, or an
        OpenAI-compatible endpoint of your own — LM Studio, Ollama, llama.cpp,
        vLLM, a gateway at work — which usually needs no key at all and sends
        nothing off your network. Either way it is kept on the server and used
        only for your own requests.
      </p>

      <.callout id="ai-model-cost-warning" kind={:warning} class="mt-4">
        Choose cheaper models where possible: the model you pick sets what each
        request costs.
      </.callout>

      <.ai_status
        ai={@ai}
        ai_default_endpoint={@ai_default_endpoint}
        ai_default_model={@ai_default_model}
        ai_key={@ai_key}
        ai_key_set_at={@ai_key_set_at}
        ai_key_shared?={@ai_key_shared?}
        myself={@myself}
      />

      <.ai_provider_form
        ai={@ai}
        ai_default_endpoint={@ai_default_endpoint}
        ai_key={@ai_key}
        ai_key_form_key={@ai_key_form_key}
        ai_models={@ai_models}
        ai_listing?={@ai_listing?}
        myself={@myself}
      />

      <p :if={@ai_models_error} class="mt-4 rounded-xl bg-error/10 p-3 text-sm">
        {@ai_models_error}
      </p>

      <.ai_model_picker
        ai={@ai}
        ai_default_endpoint={@ai_default_endpoint}
        ai_models={@ai_models}
        myself={@myself}
      />
    </section>
    """
  end

  attr :ai, :any, required: true
  attr :ai_default_endpoint, :any, required: true
  attr :ai_default_model, :any, required: true
  attr :ai_key, :any, required: true
  attr :ai_key_set_at, :any, required: true
  attr :ai_key_shared?, :any, required: true
  attr :myself, :any, required: true

  # The endpoint, key and models in use now.
  defp ai_status(assigns) do
    ~H"""
    <dl class="mt-4 grid gap-x-6 gap-y-2 text-sm sm:grid-cols-[8rem_1fr]">
      <dt class="text-base-content/50">Endpoint</dt>
      <dd class="font-mono text-xs">
        {@ai.base_url || @ai_default_endpoint}
        <span :if={!@ai.base_url} class="font-sans text-base-content/50">
          (this server's default)
        </span>
      </dd>

      <dt class="text-base-content/50">Key</dt>
      <dd class="flex flex-wrap items-center gap-3">
        <code :if={@ai_key} class="rounded bg-base-200 px-2 py-1 font-mono text-xs">{@ai_key}</code>
        <span :if={@ai_key && @ai_key_set_at} class="text-xs text-base-content/50">
          set {@ai_key_set_at |> String.slice(0, 10)}
        </span>
        <button
          :if={@ai_key}
          type="button"
          class="btn btn-ghost btn-error btn-xs"
          phx-click="remove_ai_key"
          phx-target={@myself}
          data-confirm="Remove your stored API key?"
        >Remove</button>
        <span :if={!@ai_key && @ai.base_url} class="text-base-content/50">
          none — your endpoint is being asked without one
        </span>
        <span
          :if={!@ai_key && !@ai.base_url && @ai_key_shared?}
          class="text-base-content/50"
        >
          none of your own; this server has a shared key, which is what your
          requests use for now
        </span>
        <span
          :if={!@ai_key && !@ai.base_url && !@ai_key_shared?}
          class="text-base-content/50"
        >
          none, so AI features are off for you
        </span>
      </dd>

      <dt class="text-base-content/50">Model</dt>
      <dd class="font-mono text-xs">
        {@ai.model || @ai_default_model || "whatever the endpoint has loaded"}
        <span :if={!@ai.model} class="font-sans text-base-content/50">
          (not picked)
        </span>
      </dd>

      <dt :if={@ai.embed_model} class="text-base-content/50">Embedding</dt>
      <dd :if={@ai.embed_model} class="font-mono text-xs">{@ai.embed_model}</dd>
    </dl>
    """
  end

  attr :ai, :any, required: true
  attr :ai_default_endpoint, :any, required: true
  attr :ai_key, :any, required: true
  attr :ai_key_form_key, :any, required: true
  attr :ai_models, :any, required: true
  attr :ai_listing?, :any, required: true
  attr :myself, :any, required: true

  defp ai_provider_form(assigns) do
    ~H"""
    <form
      id={"ai-provider-form-#{@ai_key_form_key}"}
      phx-submit="save_ai_provider"
      phx-target={@myself}
      class="mt-5 border-t border-base-content/10 pt-5"
    >
      <div class="grid gap-3 sm:grid-cols-2">
        <div>
          <.input
            type="url"
            name="base_url"
            value={@ai.base_url}
            label="Endpoint"
            placeholder={@ai_default_endpoint}
            class="input field field-mono w-full"
            autocomplete="off"
          />
          <p class="-mt-1 text-xs text-base-content/50">
            The API root, the part before <code>/chat/completions</code>: <code>http://llm.local:1234/v1</code>. Empty for this server's default.
          </p>
        </div>
        <div>
          <.input
            type="password"
            name="api_key"
            value=""
            label="API key"
            placeholder={if @ai_key, do: "unchanged", else: "sk-or-v1-… (optional)"}
            class="input field field-mono w-full"
            autocomplete="off"
          />
          <p class="-mt-1 text-xs text-base-content/50">
            Empty keeps the key you have, and most local endpoints want none.
          </p>
        </div>
      </div>
      <p :if={@ai_key && @ai.base_url} class="mt-1 text-xs text-base-content/50">
        Your stored key is sent to your own endpoint as well — remove it if it
        should not be.
      </p>
      <div class="mt-3 flex flex-wrap items-center gap-2">
        <button type="submit" class="btn btn-primary btn-sm">Save</button>
        <button
          type="button"
          class="btn btn-sm"
          phx-click="list_ai_models"
          phx-target={@myself}
          phx-disable-with="Asking…"
        >
          {if @ai_models, do: "Refresh model list", else: "List models"}
        </button>
        <span class="text-xs text-base-content/50">
          {if @ai_listing?,
            do: "asking #{@ai.base_url || @ai_default_endpoint}…",
            else: "Save the endpoint first — the list comes from what is stored."}
        </span>
      </div>
    </form>
    """
  end

  attr :ai, :any, required: true
  attr :ai_default_endpoint, :any, required: true
  attr :ai_models, :any, required: true
  attr :myself, :any, required: true

  # The models the endpoint listed, to pick from.
  defp ai_model_picker(assigns) do
    ~H"""
    <form
      :if={@ai_models}
      phx-submit="save_ai_model"
      phx-target={@myself}
      class="mt-4 rounded-xl bg-base-200/60 p-4"
    >
      <p class="text-xs text-base-content/60">
        {length(@ai_models)} model(s) on {@ai.base_url || @ai_default_endpoint}.
      </p>
      <div class="mt-2">
        <.input
          type="select"
          name="model"
          value={@ai.model || ""}
          label="Model"
          prompt="— this server's default —"
          options={model_options(chat_models(@ai_models), @ai.model)}
          class="w-full select font-mono text-xs"
        />
      </div>
      <div :if={embedding_models(@ai_models) != []}>
        <.input
          type="select"
          name="embed_model"
          value={@ai.embed_model || ""}
          label="Embedding model (semantic search)"
          prompt="— this server's default —"
          options={model_options(embedding_models(@ai_models), @ai.embed_model)}
          class="w-full select font-mono text-xs"
        />
        <p class="-mt-1 text-xs text-base-content/50">
          Only read for the account that indexes (Configuration → AI for search), and
          changing it means a reindex — the old vectors are not comparable.
        </p>
      </div>
      <input
        :if={embedding_models(@ai_models) == []}
        type="hidden"
        name="embed_model"
        value={@ai.embed_model}
      />
      <button type="submit" class="btn btn-primary btn-sm">Use this model</button>
    </form>
    """
  end

  # Not drawn at all on a server with no Google OAuth client (W-1690).
  attr :status, :any, required: true

  defp google_drive(%{status: :not_configured} = assigns), do: ~H""

  defp google_drive(assigns) do
    ~H"""
    <section
      id="google-drive"
      class="rounded-2xl bg-base-100 p-6 shadow-sm ring-1 ring-base-content/10"
    >
      <h2 class="section-title">Google Drive</h2>
      <p class="text-sm text-base-content/60">
        Meeting recordings stay on your Google Drive. Connect it, read-only, and a
        vault of yours can play them beside their transcripts. Nothing is copied
        here.
      </p>
      <p :if={match?({:connected, _}, @status)} id="google-drive-status" class="mt-4 text-sm">
        <.icon name="hero-check-circle" class="size-4 text-success" /> Connected{google_as(@status)}.
      </p>
      <p :if={@status == :revoked} id="google-drive-status" class="mt-4 text-sm text-warning">
        <.icon name="hero-exclamation-triangle" class="size-4" />
        Google no longer accepts this connection. Connect again to mend it.
      </p>
      <p :if={@status == :not_connected} id="google-drive-status" class="mt-4 text-sm">
        Not connected.
      </p>
      <div class="mt-4 flex gap-2">
        <.link
          :if={@status in [:not_connected, :revoked]}
          href={~p"/account/google/connect"}
          id="google-drive-connect"
          class="btn btn-primary btn-sm"
        >
          Connect Google Drive
        </.link>
        <.link
          :if={@status != :not_connected}
          href={~p"/account/google"}
          method="delete"
          id="google-drive-disconnect"
          data-confirm="Disconnect Google Drive? Recordings in your wiki stop playing until you connect again."
          class="btn btn-ghost btn-sm"
        >
          Disconnect
        </.link>
      </div>
    </section>
    """
  end

  defp google_as({:connected, email}) when is_binary(email), do: " as " <> email
  defp google_as(_), do: ""
end

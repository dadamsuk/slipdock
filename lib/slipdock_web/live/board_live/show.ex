defmodule SlipdockWeb.BoardLive.Show do
  use SlipdockWeb, :live_view

  require Logger

  import SlipdockWeb.SlipdockComponents
  import SlipdockWeb.SwimlaneComponents
  import SlipdockWeb.TableComponents
  import SlipdockWeb.TimelineComponents
  import SlipdockWeb.CalendarComponents
  import SlipdockWeb.OutlineComponents
  import SlipdockWeb.NarrativeComponents
  import SlipdockWeb.PrioritiseComponents
  import SlipdockWeb.BoardLive.Paths
  import SlipdockWeb.BoardLive.Helpers
  import SlipdockWeb.BoardLive.Items
  import SlipdockWeb.BoardLive.BoardView
  import SlipdockWeb.BoardLive.State

  alias Slipdock.{
    Access,
    Accounts,
    Automations,
    Boards,
    BulkEdit,
    Favourites,
    Sprints,
    Swimlanes,
    Wiki
  }

  alias Slipdock.Boards.{
    Attachment,
    Card,
    Column
  }

  alias SlipdockWeb.Params

  alias SlipdockWeb.BoardLive.{
    DisplayPrefs,
    Keyboard,
    SearchResults,
    Selection,
    Sharing,
    SnoozeEvents,
    ViewEvents
  }

  alias Slipdock.Swimlanes.Config

  @empty_filters Slipdock.Filters.empty()

  # The panels that show the whole board, rather than what a view or a card
  # selects.
  @board_panels [:archive, :tags, :activity]

  ## Lifecycle ---------------------------------------------------------------

  # Every event is in one of the lists below, and one that is in none of them
  # is refused (see the guards at the top of `handle_event/3`). A handler
  # nobody remembered to classify fails closed — it does nothing — instead of
  # running for anyone who can open the board, which is how a pushEvent with
  # somebody else's card id once reached `delete_archived`.
  #
  # And whichever list it is in, a handler that takes an id from the client
  # proves that id is on this board (or the open card) before using it: write
  # access here is no reason to touch a row on another board.

  # Events that change the board; refused with read-only access.
  @board_write_events ~w(add_column rename_column move_column quick_add_card move_card place_page focus_move
    focus_hold focus_add swim_move swim_quick_add cal_quick_add swim_save_view
    swim_update_view swim_rename_view swim_delete_view bulk_apply) ++ SnoozeEvents.write_events()
  # Events whose handler checks the permission itself, because what it acts
  # on is not the open board or the open card: a card named by id, a page,
  # another board, a sprint picked from several boards.
  @self_checked_events ~w(share revoke_grant toggle_complete table_update table_toggle prio_field prio_vote timeline_move
    timeline_schedule cal_move toggle_favourite dismiss_stand_in toggle_show_all mute_waiting unmute_waiting)
  # Events that change nothing stored: filters, panels opening and closing,
  # forms being typed into, the keyboard's place on the board.
  @read_events ~w(search filter_tag filter_kind filter_priority filter_flag filter_due
    filter_stuck filter_driver filter_origin filter_field toggle_hide_completed clear_filters start_add_column cancel_add_column
    start_rename_column cancel_rename_column start_add_card aim_document cancel_add_card
    quick_add_change open_card open_page focus_column focus_card focus_open focus_end
    validate_document swim_config swim_set swim_clear_filters table_sort cal_toggle_day
    swim_toggle_row swim_start_add swim_cancel_add outline_add_sub outline_page toggle_select_mode
    clear_selection select_list select_all_in_list display_restore resync col_move col_key
    col_width) ++
                 SnoozeEvents.read_events() ++ SearchResults.read_events()

  # Events only the board owner may perform.
  @owner_events ~w(swim_publish_view swim_unpublish_view resume_pause release_now)

  @known_events @owner_events ++ @board_write_events ++ @self_checked_events ++ @read_events

  # Events gated on what the reader may do on this board: the level is read
  # again before each (`access_hook/3`, #2981). Sharing a view is the
  # owner's, checked in `share_target/2`.
  @access_events @owner_events ++ @board_write_events ++ ~w(share revoke_grant)

  # Handled by `BoardLive.ViewEvents` and `BoardLive.Keyboard`, once the
  # guards have let them through.
  @view_events ViewEvents.events()
  @keyboard_events Keyboard.events()
  @snooze_events SnoozeEvents.events()
  @search_events SearchResults.events()

  @doc false
  # For the test that every `handle_event/3` clause is in one of the lists.
  def known_events, do: @known_events

  @impl true
  def mount(%{"id" => id} = params, _session, socket) do
    board = Boards.get_board!(id)
    user = socket.assigns.current_user
    perm = Access.board_permission(user, board)
    # A card shared on its own: the board stays hidden, only that card opens.
    card_only = perm == :none and card_readable?(user, board, params["card_id"])

    cond do
      perm == :none and not card_only ->
        {:ok,
         socket
         |> put_flash(:error, "You don't have access to that board.")
         |> push_navigate(to: ~p"/")}

      # A Knowledge Base is a wiki and nothing else (W-2201): its board
      # opens as its place in the wiki.
      Slipdock.Boards.Board.wiki?(board) ->
        {:ok, push_navigate(socket, to: knowledge_base_url(board))}

      true ->
        mount_board(board, user, perm, card_only, socket)
    end
  end

  defp knowledge_base_url(board) do
    case Slipdock.Vaults.for_board(board) do
      nil ->
        ~p"/boards/#{board}/wiki"

      vault ->
        SlipdockWeb.VaultUrls.url(vault, Slipdock.Vaults.addresses(vault).boards[board.id] || "")
    end
  end

  defp mount_board(board, user, perm, card_only, socket) do
    # What the page draws, as a hash, for `resync` to compare (#2918).
    fingerprint = Boards.PubSub.fingerprint(board.id)

    if connected?(socket) do
      Boards.PubSub.subscribe(board.id)
      Boards.PubSub.subscribe_templates()
      Automations.subscribe_callbacks(board.id)
      Slipdock.Runners.subscribe_board(board.id)
      Slipdock.Releases.subscribe(board)
      # A deploy arriving moves the delivery strip (#1134).
      Phoenix.PubSub.subscribe(Slipdock.PubSub, Slipdock.Deployments.topic(board))
      # The reader's card views (#2031), changed here or anywhere else.
      Slipdock.CardViews.subscribe(user)
    end

    {:ok,
     socket
     |> attach_hook(:refresh_access, :handle_event, &access_hook/3)
     |> assign(
       perm: perm,
       can_write: Access.can_write?(perm),
       inbound: Access.can_write?(perm) and Slipdock.Inbound.enabled?(),
       can_manage: perm == :owner,
       # Adding a field from the table's header (#3610) asks what board
       # settings' Fields ask: write on the tree's root board.
       can_edit_fields: Slipdock.Policy.can?(:edit_field, board),
       focus_field: nil,
       view_only: perm == :view,
       card_only: card_only,
       allowed_views: Access.accessible_views(user, board),
       groups: Accounts.list_groups(user),
       # The placed wiki page whose panel is open (`?page=`); the panel
       # itself is `BoardLive.PageComponent`.
       page_id: nil,
       view_grants: [],
       share_key: 0,
       fingerprint: fingerprint
     )
     |> mount_assigns(board)
     |> assign_card_views()}
  end

  # What the reader may do is read again before the guards at the top of
  # `handle_event/3` (#2981): the assigns were worked out at mount or the
  # last reload, and a lowering the board is never told of (a group's
  # membership, a grant on the card a sub-board hangs from) leaves them
  # saying what was true then. A reader with no access left is being sent
  # away, and the event goes no further.
  defp access_hook(event, _params, socket) when event in @access_events do
    socket = refresh_access(socket)
    if socket.redirected, do: {:halt, socket}, else: {:cont, socket}
  end

  defp access_hook(_event, _params, socket), do: {:cont, socket}

  # A write the context refuses (`Slipdock.Policy`) is said in a flash,
  # whatever the handler made of it (`SlipdockWeb.Refusals`, #3169).
  defp refusals(socket, handler),
    do: SlipdockWeb.Refusals.said(socket, handler, &put_flash(&1, :error, &2))

  # A write of the page's own the context refused, said in a flash (#3169).
  defp refused(socket, {:error, %Slipdock.Policy.Refused{message: message}}),
    do: put_flash(socket, :error, message)

  defp refused(socket, _result), do: socket

  # On a board set to close on complete (#3473), completing the open card
  # from its panel's icon closes it and returns to the board. Marking it
  # incomplete again, or the icon on a tile, leaves the page as it is.
  defp close_on_complete(
         %{assigns: %{board: %{close_on_complete: true}, card: %Card{id: id}}} = socket,
         %{"from" => "panel"},
         {:ok, %Card{id: id, completed: true}}
       ) do
    to = socket.assigns.paths.close

    if socket.assigns.card_only,
      do: push_navigate(socket, to: to),
      else: push_patch(socket, to: to)
  end

  defp close_on_complete(socket, _params, _toggled), do: socket

  defp mount_assigns(socket, board) do
    socket
    |> assign(SnoozeEvents.mount_assigns())
    |> assign(SearchResults.mount_assigns())
    |> assign(
      board: Access.hide_unreadable_dependencies(socket.assigns.current_user, board),
      # Read from the board row and the cached settings: no query of its own.
      page_title: board.name,
      # The flow numbers over the lists, when the owner has turned them on.
      pulse: board_pulse(board),
      # The delivery numbers (#1134), when the board's delivery metrics are on.
      dora: board_dora(board),
      # What the runners are doing, for the Right now line (#2103).
      right_now: board_now(board),
      # The tree's open runner pauses, for the banner (#1116).
      pauses: board_pauses(board),
      # Where a batched tree's releases stand, for the banner (#2835).
      release: board_release(board, socket.assigns.current_user),
      # The mute keeping this tree off my Waiting on you, if any (#2069).
      waiting_muted: waiting_muted(socket.assigns.current_user, board),
      # Who `@` offers in a description or a comment: the board's members.
      mention_people: SlipdockWeb.Mention.people(board),
      filters: @empty_filters,
      # The wiki page whose code is in the search box, if any.
      page_hit: nil,
      card_hit: nil,
      adding_to: nil,
      # The list a document dropped on the board belongs to: set the moment
      # the file picker opens, because the upload itself carries no column.
      document_column: nil,
      adding_column: false,
      focus: nil,
      # Select mode (#592): clicking a card picks it out instead of opening
      # it, and `bulk_bar/1` changes every card picked out at once.
      select_mode: false,
      selected: MapSet.new(),
      select_anchor: nil,
      # The reader's timezone: a snoozed card's day is theirs (W-1803).
      zone: Slipdock.Timezones.of(socket.assigns.current_user),
      bulk_destinations: [],
      page_jumps: [],
      renaming_column: nil,
      form_key: 0,
      card: nil,
      mode: :board,
      panel: nil,
      archive_query: "",
      paths: %{},
      swim: %Config{},
      swim_base: %Config{},
      swim_view: nil,
      swim_dirty: false,
      swim_query: [],
      swim_collapsed: MapSet.new(),
      swim_adding: nil,
      grid: nil,
      table_rows: nil,
      timeline: nil,
      calendar: nil,
      outline: nil,
      # The outline's open add-a-subcard row (a card id) and its page.
      outline_adding: nil,
      outline_page: 1,
      narrative: nil,
      prioritise: nil,
      cal_expanded: MapSet.new(),
      ancestry: Boards.ancestry(board),
      templates: Boards.Templates.list_templates(socket.assigns.current_user),
      users: Access.visible_users(socket.assigns.current_user),
      # Who the card and page pickers offer: only people who could be put on
      # one (see `Boards.Cards.resolve_assignees/3`), not everybody in the directory.
      assignable: assignable_users(board, socket.assigns.current_user),
      quick_preview: %{},
      # Whether `BoardLive.MoveBoardComponent` has its picker open.
      moving_board: false,
      # Whether `BoardLive.SprintComponent` has its picker open.
      sprint_picking: false,
      sprint_of: Sprints.sprint_of_board(board),
      favourites: Favourites.marks(socket.assigns.current_user),
      # The count beside Automations in the menu; the panel itself is
      # `BoardLive.AutomationsComponent`, which keeps this up to date.
      rules: [],
      ai?: Slipdock.AI.configured?(socket.assigns.current_user),
      # `?waiting=me` (#2095): the lists keep only what waits on the reader.
      waiting_filter: false
    )
    |> assign_waiting_tree()
    |> assign_columns()
    |> allow_uploads()
  end

  # A file dropped at the foot of a list: a card of its own, named after the
  # file, with the file attached. (A card's own uploads are the card panel's,
  # `BoardLive.CardComponent`.)
  defp allow_uploads(socket) do
    allow_upload(socket, :list_document,
      accept: :any,
      max_entries: 5,
      max_file_size: Attachment.max_size(),
      auto_upload: true,
      progress: &handle_upload/3
    )
  end

  # Called as each chunk lands; stores the file once the whole upload is in.
  # A file dropped at the foot of a list becomes a card of its own: named
  # after the file, with the file attached. "Add a document" is a shortcut to
  # adding a card, not a fourth kind of thing on the board.
  defp handle_upload(:list_document, %{done?: false}, socket), do: {:noreply, socket}

  # A finished upload is a write that never passes `access_hook/3` (it is
  # the upload's progress callback, not an event), so it reads the reader's
  # level again itself before the `can_write` guard (#3000).
  defp handle_upload(:list_document, entry, socket) do
    socket = refresh_access(socket)
    if socket.redirected, do: {:noreply, socket}, else: store_document(entry, socket)
  end

  defp store_document(entry, socket) do
    column =
      Enum.find(socket.assigns.board.columns, &(&1.id == socket.assigns.document_column))

    cond do
      # Never fail quietly here: a file that vanishes without a word is
      # indistinguishable from a button that does nothing.
      not socket.assigns.can_write ->
        {:noreply,
         socket
         |> cancel_upload(:list_document, entry.ref)
         |> put_flash(:error, "You have read-only access to this board.")}

      is_nil(column) ->
        {:noreply,
         socket
         |> cancel_upload(:list_document, entry.ref)
         |> put_flash(:error, "Couldn't tell which list that file was for — try again.")}

      true ->
        result =
          consume_uploaded_entry(socket, entry, fn %{path: path} ->
            {:ok, document_card(column, entry, path)}
          end)

        case result do
          {:ok, card} ->
            {:noreply,
             socket
             |> put_flash(:info, "Added “#{card.title}” to #{column.name}.")
             |> reload_board()}

          _ ->
            {:noreply,
             socket |> put_flash(:error, "Couldn't put that file on the board.") |> reload_board()}
        end
    end
  end

  defp document_card(column, entry, path) do
    meta = %{
      filename: entry.client_name,
      content_type: entry.client_type,
      size: entry.client_size
    }

    with {:ok, card} <- Boards.Cards.create_card(column, %{"title" => document_title(entry)}),
         {:ok, _} <- Boards.Attachments.add_attachment(card, meta, path) do
      {:ok, card}
    end
  end

  # A file's name is a fair card title; the extension is not part of it.
  defp document_title(entry) do
    case entry.client_name |> Path.basename() |> Path.rootname() |> String.trim() do
      "" -> entry.client_name
      title -> String.slice(title, 0, 200)
    end
  end

  defp card_readable?(_user, _board, nil), do: false

  defp card_readable?(user, board, card_id) do
    case load_card(board, card_id) do
      {:ok, card} -> Access.can_read?(Access.card_permission(user, card))
      :error -> false
    end
  end

  defp page_panel_path(socket, id),
    do: append_query(socket.assigns.paths.close, page: id)

  @impl true
  def handle_params(params, uri, socket) do
    {mode, panel} = split_action(socket.assigns.live_action)
    # Where the tab is: `DisplayPrefs.restore/2` patches this address, so a
    # card a fresh mount opened stays open (#2019).
    socket = assign(socket, mode: mode, panel: panel, current_uri: uri)

    # Leaving the board view, or opening a card, ends whatever the keyboard held.
    socket = if mode == :board and is_nil(panel), do: socket, else: assign(socket, focus: nil)

    socket =
      socket
      |> assign_waiting_filter(params["waiting"] == "me")
      |> assign_swimlanes(params)
      |> assign_field_filters()
      |> assign_paths()
      |> assign_page_jumps()
      |> apply_panel(panel, params)
      # `?page=<id>` opens a placed wiki page's panel over whatever view you
      # are on. A query parameter rather than a route because it has to work
      # in all eight modes, and a route each would be eight more.
      |> assign(page_id: params["page"])
      # `?at=comment-12`, `?at=transcript-5-part-2`: where in the card a
      # search result points (see `SlipdockWeb.SearchLinks`).
      |> assign(card_at: SlipdockWeb.SearchLinks.at(params["at"]))
      # `?tab=gardening`: which tab the settings panel opens on.
      |> assign(settings_tab: params["tab"])
      |> scroll_to_anchor()
      |> DisplayPrefs.sync()

    # A view-only reader's lists follow the view just loaded.
    socket = if socket.assigns.view_only, do: assign_columns(socket), else: socket

    if socket.assigns.view_only and is_nil(socket.redirected) do
      {:noreply, enforce_view_only(socket, params)}
    else
      {:noreply, scroll_to_list(socket, params["list"])}
    end
  end

  # The toolbar's custom-field filters are the view's (#3608): read from the
  # address or the saved view each time it changes; a field since deleted
  # is dropped. The lists are drawn again only when they change.
  defp assign_field_filters(%{assigns: %{swim: swim, board: board, filters: filters}} = socket) do
    updated = Slipdock.Filters.put_saved_fields(filters, board.fields, swim.field_filters)

    if updated == filters,
      do: socket,
      else: socket |> assign(filters: updated) |> assign_columns()
  end

  defp assign_field_filters(socket), do: socket

  # `?waiting=me`, from an epic's chip (#2095): only when it changes, since
  # the lists are drawn again for it.
  defp assign_waiting_filter(%{assigns: %{waiting_filter: on}} = socket, on), do: socket

  defp assign_waiting_filter(socket, on),
    do: socket |> assign(waiting_filter: on) |> assign_columns()

  # `?list=<id>` arrives from a favourited list (see `Slipdock.Favourites`).
  # The board is wider than the screen — a phone shows one list at a time —
  # so opening it at the list you asked for is the difference between two
  # taps and two taps plus a swipe hunt. The browser does the scrolling; the
  # server only says which one.
  # The panel is drawn after this is pushed; the browser waits for the element.
  defp scroll_to_anchor(%{assigns: %{panel: :card, card: %Card{}, card_at: at}} = socket)
       when is_binary(at),
       do: push_event(socket, "scroll-to-anchor", %{id: at})

  defp scroll_to_anchor(socket), do: socket

  defp scroll_to_list(socket, nil), do: socket

  defp scroll_to_list(socket, id) do
    if Enum.any?(socket.assigns.board.columns, &(to_string(&1.id) == id)),
      do: push_event(socket, "scroll-to-list", %{id: id}),
      else: socket
  end

  # With view-only access the board is reachable only through granted saved
  # views, in the mode each was saved in, with the view's own settings.
  defp enforce_view_only(socket, params) do
    %{allowed_views: allowed, board: board} = socket.assigns
    wanted = find_view(board, params["view"])

    view =
      if wanted && Enum.any?(allowed, &(&1.id == wanted.id)),
        do: wanted,
        else: List.first(allowed)

    cond do
      is_nil(view) ->
        socket
        |> put_flash(:error, "No views of that board are shared with you.")
        |> push_navigate(to: ~p"/")

      socket.assigns.swim_view == nil or socket.assigns.swim_view.id != view.id or
        socket.assigns.swim_dirty or mode_name(socket) != Config.from_map(view.config).mode ->
        push_patch(socket, to: view_path(board, view))

      true ->
        socket
    end
  end

  defp apply_panel(%{assigns: %{card_only: true}} = socket, nil, _),
    do: push_navigate(socket, to: ~p"/")

  # The archive, tags and activity panels are the whole board's, so they are
  # for its readers: access through one card or one saved view doesn't open
  # them.
  defp apply_panel(%{assigns: %{card_only: true}} = socket, panel, _)
       when panel in @board_panels,
       do: socket |> assign(panel: nil, card: nil) |> push_navigate(to: ~p"/")

  defp apply_panel(%{assigns: %{view_only: true}} = socket, panel, _)
       when panel in @board_panels do
    socket
    |> assign(panel: nil, card: nil)
    |> put_flash(:error, "That isn't part of the view shared with you.")
    |> push_patch(to: socket.assigns.paths.close)
  end

  defp apply_panel(socket, nil, _),
    do: assign(socket, card: nil)

  defp apply_panel(socket, :card, %{"card_id" => card_id}) do
    case load_card(socket.assigns.board, card_id) do
      {:ok, %Card{stand_in_for_id: target} = stand_in} when not is_nil(target) ->
        socket |> push_patch(to: socket.assigns.paths.close) |> open_stand_in(stand_in)

      {:ok, card} ->
        socket |> assign(card: card) |> assign_card_access()

      :error ->
        missing_card(socket, card_id)
    end
  end

  defp apply_panel(socket, :activity, _), do: socket

  # `?card=123` is where an archived card's own link lands: the archive,
  # searched for that card.
  defp apply_panel(socket, :archive, params) do
    query =
      case Boards.Links.card_ref(to_string(params["card"])) do
        nil -> ""
        id -> "##{id}"
      end

    assign(socket, archive_query: query)
  end

  defp apply_panel(socket, :tags, _), do: socket

  defp apply_panel(socket, :automations, _), do: socket

  defp apply_panel(socket, :settings, _), do: socket

  # A card that isn't live on this board: an archived one is shown where it
  # can be restored, to a reader of the board; anything else has gone.
  defp missing_card(socket, card_id) do
    %{board: board, card_only: card_only, view_only: view_only, paths: paths} = socket.assigns

    case !card_only && !view_only && Boards.Cards.get_archived_card(board.id, card_id) do
      %Card{id: id} ->
        socket
        |> put_flash(:info, "That card is archived.")
        |> push_patch(to: append_query(paths.archive, card: id))

      _ ->
        socket
        |> put_flash(:error, "That card no longer exists.")
        |> push_patch(to: paths.close)
    end
  end

  # Opening a stand-in opens the card it stands for, on that card's own board
  # — for a reader who may see it there. One who may not still has the
  # stand-in's title and status, which is all it was ever going to say.
  defp open_stand_in(socket, %Card{stand_in_for_id: target_id}) do
    case Boards.Cards.get_card(target_id) do
      nil ->
        put_flash(socket, :info, "The card this stood for has been deleted.")

      %Card{archived_at: at} when not is_nil(at) ->
        put_flash(socket, :info, "The card this stood for has been archived.")

      target ->
        if Access.can_read?(Access.card_permission(socket.assigns.current_user, target)),
          do: push_navigate(socket, to: ~p"/boards/#{target.board_id}/cards/#{target.id}"),
          else: put_flash(socket, :info, "That card is on a board you can't open.")
    end
  end

  ## Paths: every panel is reachable from both modes, and in swimlane mode
  ## the view configuration travels along in the query string.

  ## Swimlane configuration ---------------------------------------------------

  ## Quick add ------------------------------------------------------------------

  defp quick_parse(socket, title, target) do
    Slipdock.QuickAdd.parse(title, socket.assigns.board,
      users: socket.assigns.users,
      columns: target.columns,
      today: Slipdock.Timezones.today(socket.assigns.zone)
    )
  end

  # Where the card goes: the board itself, or the sub-board of `parent_card`,
  # made from the Simple template when the card has none yet (the outline's
  # add icon is on every row). The wire sends a string; a caller with the id
  # already in hand sends the integer.
  defp column_id(id) when is_integer(id), do: id
  defp column_id(id), do: Params.id(id)

  defp quick_add_target(board, nil), do: {:ok, board, nil}
  defp quick_add_target(board, ""), do: {:ok, board, nil}

  defp quick_add_target(board, parent_id) do
    with %Card{} = card <- Boards.Cards.get_card(parent_id),
         true <- card.board_id == board.id or Enum.member?(tree_board_ids(board), card.board_id),
         {:ok, sub_id} <- sub_board_id(card) do
      {:ok, Boards.get_board!(sub_id), card}
    else
      {:error, message} when is_binary(message) -> {:error, message}
      _ -> {:error, "That card has no subcards board."}
    end
  end

  defp sub_board_id(%Card{sub_board: %{id: id}}), do: {:ok, id}

  defp sub_board_id(%Card{} = card) do
    with {:ok, template} <- Boards.Templates.find_template(nil, "Simple"),
         {:ok, sub} <- Boards.create_sub_board(card, template) do
      {:ok, sub.id}
    end
  end

  defp tree_board_ids(%{rollup: %{boards: boards}}) when is_map(boards), do: Map.keys(boards)
  defp tree_board_ids(_), do: []

  # What a table group stands for, as swimlane ops (see Swimlanes.move_ops/5).
  defp quick_add_ops(_config, nil), do: {:ok, []}
  defp quick_add_ops(_config, ""), do: {:ok, []}

  defp quick_add_ops(config, key) do
    ops = Swimlanes.move_ops(config.rows, nil, nil, key, config)

    case Enum.find(ops, &match?({:error, _}, &1)) do
      {:error, message} -> {:error, message}
      nil -> {:ok, ops}
    end
  end

  defp quick_ops_column(board, ops) do
    Enum.find_value(ops, fn
      {:column, id} -> Enum.find(board.columns, &(&1.id == id))
      _ -> nil
    end)
  end

  defp quick_param_column(_board, nil), do: nil
  defp quick_param_column(_board, ""), do: nil

  defp quick_param_column(board, id),
    do: Enum.find(board.columns, &(to_string(&1.id) == to_string(id)))

  ## AI ------------------------------------------------------------------------

  # The page as the assistant sees it: the cards the current view shows (the
  # board's own cards, filtered as the mode filters them) and the open card,
  # its dependencies seen as the reader may see them.
  defp ai_source(mode, board, columns, config, card, users, perm, user) do
    %{
      kind: :board,
      board: board,
      cards: ai_cards(mode, board, columns, config),
      # The board's wiki, so a request about documents is answered with
      # documents rather than with cards whose titles contain the word.
      pages: ai_pages(board, perm, user),
      mode: mode,
      card: card && Access.hide_unreadable_dependencies(user, card),
      users: users
    }
  end

  # The pages the reader may read, as the wiki itself lists them: drafts only
  # for someone who could have written them. Read on the board reaches every
  # page; below it, each page is held to its own permission.
  defp ai_pages(board, perm, user) do
    pages =
      Wiki.list_pages(board, if(Access.can_write?(perm), do: [], else: [status: "published"]))

    if Access.can_read?(perm),
      do: pages,
      else: Enum.filter(pages, &Access.can_read?(Access.page_permission(user, &1)))
  end

  defp ai_cards(:board, _board, columns, _config), do: Enum.flat_map(columns, & &1.cards)

  defp ai_cards(_mode, board, _columns, config) do
    board.columns
    |> Enum.flat_map(& &1.cards)
    |> Enum.filter(&Swimlanes.matches?(&1, config))
  end

  ## PubSub ------------------------------------------------------------------

  defp drain_board_changed do
    receive do
      {:board_changed, _id} -> drain_board_changed()
    after
      0 -> :ok
    end
  end

  # The Right now line's counts (#2103), only while Agentic Building is on.
  defp board_now(board) do
    if Slipdock.AgenticBuilding.on?(board), do: Slipdock.Now.counts(board)
  end

  defp job_changed(socket, card_id) do
    if match?(%{panel: :card, card: %Card{id: ^card_id}}, socket.assigns),
      do:
        send_update(SlipdockWeb.BoardLive.CardComponent, id: "card-panel", jobs_changed: card_id)
  end

  defp drain_jobs_changed(socket) do
    receive do
      {:jobs_changed, card_id} ->
        job_changed(socket, card_id)
        drain_jobs_changed(socket)
    after
      0 -> :ok
    end
  end

  # A runner moved one of this board's jobs along: the open card shows it,
  # and every tile's state line is worked out again (#1117) — once for all
  # the changes already waiting, not once each, since heartbeats come often.
  @impl true
  def handle_info({:jobs_changed, card_id}, socket) do
    job_changed(socket, card_id)
    drain_jobs_changed(socket)

    {:noreply,
     socket
     |> assign(
       board: Boards.put_states(socket.assigns.board),
       right_now: board_now(socket.assigns.board)
     )
     |> assign_columns()}
  end

  # More of a shown job's live log arrived (#1871): its log reads the new lines.
  def handle_info({:transcript, job_id, _lines}, socket) do
    SlipdockWeb.BoardLive.JobLogComponent.notify(job_id)
    {:noreply, socket}
  end

  def handle_info({:deployment, deployment}, socket) do
    # The settings wizard waits for the first deploy (#1134).
    if socket.assigns[:panel] == :settings,
      do:
        send_update(SlipdockWeb.BoardLive.SettingsComponent,
          id: "settings",
          deployment_arrived: deployment
        )

    {:noreply, assign(socket, dora: board_dora(socket.assigns.board))}
  end

  # The reader changed a card view, here or in another tab (#2031).
  # A release was asked for, started or ended on this tree (#2835).
  def handle_info({:release_changed, _root_id}, socket),
    do:
      {:noreply,
       assign(socket, release: board_release(socket.assigns.board, socket.assigns.current_user))}

  # The table header's field editor added a field (#3647).
  def handle_info(
        {SlipdockWeb.FieldEditorComponent, "table-field-editor", {:saved, field}},
        socket
      ),
      do: {:noreply, SlipdockWeb.BoardLive.ViewEvents.field_added(socket, field)}

  def handle_info({SlipdockWeb.FieldEditorComponent, _id, _message}, socket),
    do: {:noreply, socket}

  def handle_info({:card_views_changed, _user_id}, socket) do
    {:noreply, socket |> assign_card_views() |> refresh_swimlanes()}
  end

  def handle_info({:board_changed, _id}, socket) do
    # A burst of writes (an import, an automation, a bulk move) queues one of
    # these per write; one reload answers all that have already arrived.
    drain_board_changed()
    {:noreply, catch_up(socket)}
  end

  # A callback finished: the panel's log, and the rule's own last run, move on.
  def handle_info({:callbacks_changed, _id}, %{assigns: %{panel: :automations}} = socket) do
    send_update(SlipdockWeb.BoardLive.AutomationsComponent, id: "automations", refresh: true)
    {:noreply, socket}
  end

  def handle_info({:rules_changed, rules}, socket), do: {:noreply, assign(socket, rules: rules)}

  # Who the board is shared with changed (see `BoardLive.SettingsComponent`).
  def handle_info(:refresh_assignable, socket), do: {:noreply, refresh_assignable(socket)}

  def handle_info({:moving_board, moving}, socket),
    do: {:noreply, assign(socket, moving_board: moving)}

  def handle_info({:sprint_picking, picking}, socket),
    do: {:noreply, assign(socket, sprint_picking: picking)}

  # A flash raised by one of the board's components (see `Helpers.flash/3`).
  def handle_info({:put_flash, kind, message}, socket),
    do: {:noreply, put_flash(socket, kind, message)}

  # A component changed the board in a way the reader should see at once.
  def handle_info(:reload_board, socket), do: {:noreply, reload_board(socket)}

  def handle_info({:templates_changed}, socket) do
    {:noreply,
     assign(socket, templates: Boards.Templates.list_templates(socket.assigns.current_user))}
  end

  def handle_info(_, socket), do: {:noreply, socket}

  # The board as it is now, and the open panel with it: after a change was
  # broadcast, or one the page missed (`resync`, #2918).
  defp catch_up(socket) do
    socket = socket |> reload_board() |> refresh_swimlanes()
    board = socket.assigns.board

    socket =
      case socket.assigns do
        # Access was lost and the reader is already being sent away (#2947):
        # nothing to refresh, and a patch on top of the redirect would raise.
        _ when not is_nil(socket.redirected) ->
          socket

        %{panel: :card, card: %Card{id: id}} ->
          case load_card(board, id) do
            {:ok, card} ->
              # The reload may hand the panel the very card it has, and
              # then the panel is not updated: it asks again what the
              # reader may do with it (#2997).
              send_update(SlipdockWeb.BoardLive.CardComponent,
                id: "card-panel",
                access_changed: id
              )

              socket |> assign(card: card) |> assign_card_access()

            :error ->
              push_patch(socket, to: socket.assigns.paths.close)
          end

        %{panel: :activity} ->
          send_update(SlipdockWeb.BoardLive.ActivityComponent, id: "activity", refresh: true)
          socket

        %{panel: :archive} ->
          send_update(SlipdockWeb.BoardLive.ArchiveComponent, id: "archive", refresh: true)
          socket

        _ ->
          socket
      end

    socket
  rescue
    Ecto.NoResultsError ->
      socket
      |> put_flash(:error, "This board was deleted.")
      |> push_navigate(to: ~p"/")
  end

  ## Filters -----------------------------------------------------------------

  ## Events: access guards ------------------------------------------------------

  @impl true
  def handle_event(event, _params, socket) when event not in @known_events do
    {:noreply, put_flash(socket, :error, "That isn't something this page can do.")}
  end

  def handle_event(event, _params, %{assigns: %{can_manage: false}} = socket)
      when event in @owner_events do
    {:noreply, put_flash(socket, :error, "Only the board's owner can do that.")}
  end

  def handle_event(event, _params, %{assigns: %{can_write: false}} = socket)
      when event in @board_write_events do
    {:noreply, put_flash(socket, :error, "You have read-only access to this board.")}
  end

  # The other views' events and the keyboard's live in modules of their own;
  # they get here only past the guards above.
  def handle_event(event, params, socket) when event in @view_events,
    do: refusals(socket, fn -> ViewEvents.handle_event(event, params, socket) end)

  # The page asks whether it has missed anything (#2918): when its tab comes
  # back into view, and once a minute while it is in view
  # (`assets/js/board_resync.js`). A broadcast can go astray, and a
  # connection can stop answering without the page being told, so the page
  # doesn't rely on being told: a board whose rows no longer match what this
  # page drew is drawn again. The reply is what tells the browser the
  # connection still answers.
  def handle_event("resync", _params, socket) do
    fingerprint = Slipdock.Boards.PubSub.fingerprint(socket.assigns.board.id)

    if fingerprint == socket.assigns[:fingerprint] do
      {:reply, %{resynced: false}, socket}
    else
      Logger.warning("Board page #{socket.assigns.board.id} missed a change; resynced (#2918)")
      {:reply, %{resynced: true}, catch_up(socket)}
    end
  end

  # The reader's own Show all switch for the board (#2031): theirs, not the
  # board's, so read access is enough; nobody signed in has none to keep.
  def handle_event("toggle_show_all", _params, %{assigns: assigns} = socket) do
    case assigns do
      %{current_user: %Slipdock.Accounts.User{} = user, card_only: false, board: board} ->
        on? = not Slipdock.Swimlanes.Config.show_all?(assigns.swim)

        case Slipdock.CardViews.put_show_all(user, board, on?) do
          {:ok, _} -> {:noreply, socket |> assign_card_views() |> refresh_swimlanes()}
          {:error, _} -> {:noreply, put_flash(socket, :error, "Couldn't change Show all.")}
        end

      _ ->
        {:noreply, put_flash(socket, :error, "Sign in to keep your own card views.")}
    end
  end

  # What the browser remembered of this board's Display options (#1879).
  def handle_event("display_restore", params, socket),
    do: {:noreply, DisplayPrefs.restore(socket, params)}

  def handle_event(event, params, socket) when event in @keyboard_events,
    do: refusals(socket, fn -> Keyboard.handle_event(event, params, socket) end)

  def handle_event(event, params, socket) when event in @snooze_events,
    do: refusals(socket, fn -> SnoozeEvents.handle_event(event, params, socket) end)

  def handle_event(event, params, socket) when event in @search_events,
    do: SearchResults.handle_event(event, params, socket)

  ## Events: sharing -------------------------------------------------------------

  # Mine alone (#2069): this board's tree off, or back on, my Waiting on you.
  def handle_event("mute_waiting", _params, socket) do
    %{board: board, current_user: user} = socket.assigns
    {:ok, _} = Slipdock.Work.mute(user, board)

    {:noreply,
     socket
     |> assign(waiting_muted: waiting_muted(user, board))
     |> SlipdockWeb.AlertsHook.refresh_waiting()
     |> put_flash(:info, "Muted: nothing from #{board.name} shows on your Waiting on you.")}
  end

  def handle_event("unmute_waiting", %{"board" => id}, socket) do
    %{board: board, current_user: user} = socket.assigns
    muting = socket.assigns.waiting_muted

    # Only the mute the board shows: the board itself or one above it.
    if muting && to_string(muting.id) == to_string(id) do
      Slipdock.Work.unmute(user, muting)
    end

    {:noreply,
     socket
     |> assign(waiting_muted: waiting_muted(user, board))
     |> SlipdockWeb.AlertsHook.refresh_waiting()
     |> put_flash(
       :info,
       "Unmuted: #{(muting && muting.name) || board.name} is back on your Waiting on you."
     )}
  end

  # The release banner's Release now (#2835): the owner's.
  def handle_event("release_now", _params, socket) do
    %{board: board, current_user: user} = socket.assigns

    socket = SlipdockWeb.AgenticLive.Index.release_now(socket, board, user)
    {:noreply, assign(socket, release: board_release(board, user))}
  end

  # The banner's Resume (#1116): exactly the pause it names, the whole
  # tree's when it names no pool.
  def handle_event("resume_pause", params, socket) do
    %{board: board, current_user: user} = socket.assigns

    case Slipdock.Runners.resume(board, params["pool"], user, Slipdock.Actor.web(user)) do
      {:ok, pause} ->
        {:noreply,
         socket
         |> assign(pauses: board_pauses(board))
         |> put_flash(:info, "Resumed #{Slipdock.Runners.Pause.scope(pause)}.")}

      {:error, message} ->
        {:noreply, socket |> assign(pauses: board_pauses(board)) |> put_flash(:error, message)}
    end
  end

  def handle_event("share", %{"resource" => resource, "level" => _} = params, socket) do
    %{current_user: user, groups: groups} = socket.assigns

    with {:ok, target} <- share_target(socket, resource),
         {:ok, _} <- Sharing.share(target, params, groups, user) do
      {:noreply,
       socket
       |> update(:share_key, &(&1 + 1))
       |> refresh_grants(resource)
       |> refresh_assignable()}
    else
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("revoke_grant", %{"id" => id, "resource" => resource}, socket) do
    with {:ok, target} <- share_target(socket, resource),
         {:ok, _} <- Sharing.revoke(id, target) do
      {:noreply, socket |> refresh_grants(resource) |> refresh_assignable()}
    else
      _ -> {:noreply, put_flash(socket, :error, "Couldn't remove that access.")}
    end
  end

  ## Events: filters ---------------------------------------------------------

  # A page's code typed into the search box (`W-31`) names that page, which
  # need not be on the board at all, so the strip under the toolbar offers it.
  # A card's id (`123`, `#123`) finds that card on the board (the filter
  # matches it), and the strip offers it when it is elsewhere in the board's
  # tree, such as a subcard on an epic's board (#2097).
  def handle_event("search", %{"q" => q}, socket) do
    %{current_user: user, board: board} = socket.assigns
    page_hit = Slipdock.Wiki.page_by_code_for(user, q)
    card_hit = Boards.Links.card_elsewhere_in_tree(user, board, q)
    {:noreply, socket |> assign(page_hit: page_hit, card_hit: card_hit) |> put_filter(:q, q)}
  end

  def handle_event("filter_tag", %{"id" => id}, socket) do
    case Params.id(id) do
      nil ->
        {:noreply, socket}

      id ->
        tags = socket.assigns.filters.tags
        tags = if Enum.member?(tags, id), do: List.delete(tags, id), else: [id | tags]
        {:noreply, put_filter(socket, :tags, tags)}
    end
  end

  def handle_event("filter_kind", %{"kind" => kind}, socket) do
    kinds = socket.assigns.filters.kinds
    kinds = if Enum.member?(kinds, kind), do: kinds -- [kind], else: [kind | kinds]

    {:noreply,
     put_filter(socket, :kinds, Enum.filter(Slipdock.Kinds.keys(), &Enum.member?(kinds, &1)))}
  end

  def handle_event("filter_priority", %{"priority" => p}, socket) do
    {:noreply, put_filter(socket, :priority, toggle(socket.assigns.filters.priority, p))}
  end

  def handle_event("filter_flag", %{"flag" => f}, socket) do
    {:noreply, put_filter(socket, :flag, toggle(socket.assigns.filters.flag, f))}
  end

  def handle_event("filter_due", %{"due" => d}, socket) do
    {:noreply, put_filter(socket, :due, toggle(socket.assigns.filters.due, d))}
  end

  def handle_event("filter_stuck", _, socket) do
    {:noreply, put_filter(socket, :stuck, !socket.assigns.filters.stuck)}
  end

  def handle_event("filter_driver", %{"driver" => d}, socket) when d in ~w(agent human) do
    {:noreply, put_filter(socket, :driver, toggle(socket.assigns.filters.driver, d))}
  end

  def handle_event("filter_driver", _, socket),
    do: {:noreply, put_filter(socket, :driver, nil)}

  # Who or what made the card (#2778): one origin at a time, again to clear.
  def handle_event("filter_origin", %{"origin" => o}, socket) do
    if Enum.member?(Slipdock.Origin.buckets() |> Enum.map(&elem(&1, 0)), o),
      do: {:noreply, put_filter(socket, :origin, toggle(socket.assigns.filters.origin, o))},
      else: {:noreply, put_filter(socket, :origin, nil)}
  end

  # A custom field's condition (#3369), read by the field's kind
  # (`Slipdock.Filters.put_field/3`). A field not on this tree is ignored.
  # The view keeps them (#3608): the address carries them, so a reload and a
  # saved view do too, and `handle_params` puts them back on the filters.
  def handle_event("filter_field", %{"field" => id} = params, socket) do
    field = Enum.find(socket.assigns.board.fields, &(&1.id == Params.id(id)))

    if field do
      filters = Slipdock.Filters.put_field(socket.assigns.filters, field, params)
      kept = Slipdock.Filters.saved_fields(filters)
      {:noreply, patch_swim(socket, %{socket.assigns.swim | field_filters: kept})}
    else
      {:noreply, socket}
    end
  end

  def handle_event("toggle_hide_completed", _, socket) do
    {:noreply, put_filter(socket, :hide_completed, !socket.assigns.filters.hide_completed)}
  end

  def handle_event("clear_filters", _, socket) do
    socket =
      socket |> assign(filters: @empty_filters, page_hit: nil, card_hit: nil) |> assign_columns()

    cond do
      socket.assigns.waiting_filter ->
        {:noreply, push_patch(socket, to: ~p"/boards/#{socket.assigns.board}")}

      socket.assigns.swim.field_filters != %{} ->
        {:noreply, patch_swim(socket, %{socket.assigns.swim | field_filters: %{}})}

      true ->
        {:noreply, socket}
    end
  end

  ## Events: columns ---------------------------------------------------------

  def handle_event("start_add_column", _, socket),
    do: {:noreply, assign(socket, adding_column: true)}

  def handle_event("cancel_add_column", _, socket),
    do: {:noreply, assign(socket, adding_column: false)}

  def handle_event("add_column", %{"name" => name}, socket) do
    case Boards.Columns.create_column(socket.assigns.board, %{"name" => name}) do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(adding_column: false)
         |> push_event("scroll_end", %{})}

      {:error, %Slipdock.Policy.Refused{message: message}} ->
        {:noreply, put_flash(socket, :error, message)}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "List name can't be blank.")}
    end
  end

  def handle_event("start_rename_column", %{"id" => id}, socket) do
    {:noreply, assign(socket, renaming_column: Params.id(id))}
  end

  def handle_event("cancel_rename_column", _, socket) do
    {:noreply, assign(socket, renaming_column: nil)}
  end

  def handle_event("rename_column", %{"column_id" => id, "name" => name}, socket) do
    with %Column{} = column <- board_column(socket, id),
         {:ok, _} <- Boards.Columns.update_column(column, %{"name" => name}) do
      {:noreply, assign(socket, renaming_column: nil)}
    else
      nil -> {:noreply, assign(socket, renaming_column: nil)}
      {:error, %Slipdock.Policy.Refused{message: m}} -> {:noreply, put_flash(socket, :error, m)}
      {:error, _} -> {:noreply, put_flash(socket, :error, "List name can't be blank.")}
    end
  end

  def handle_event("move_column", %{"id" => id} = params, socket) do
    moved =
      if id = Params.id(id),
        do: Boards.Columns.move_column(socket.assigns.board.id, id, to_int(params["before"]))

    {:noreply, refused(socket, moved)}
  end

  ## Events: cards -----------------------------------------------------------

  def handle_event("start_add_card", %{"id" => id}, socket) do
    {:noreply, assign(socket, adding_to: Params.id(id))}
  end

  # The file picker is about to open: remember which list it was opened from,
  # because the upload that follows has no idea.
  def handle_event("aim_document", %{"id" => id}, socket) do
    {:noreply, assign(socket, document_column: column_id(id))}
  end

  def handle_event("cancel_add_card", _, socket), do: {:noreply, assign(socket, adding_to: nil)}

  # One line, Enter: the title with commands mixed in (see Slipdock.QuickAdd).
  # `group` (a table group key) sets what the group stands for, `column_id`
  # picks a list, `parent_card` adds a subcard beneath that card.
  def handle_event("quick_add_card", %{"title" => title} = params, socket) do
    %{board: board, swim: config} = socket.assigns
    form = params["form"]

    with {:ok, target, parent} <- quick_add_target(board, params["parent_card"]),
         {:ok, ops} <- quick_add_ops(config, params["group"]) do
      parsed = quick_parse(socket, title, target)

      column =
        parsed.column || quick_ops_column(target, ops) ||
          quick_param_column(target, params["column_id"]) || List.first(target.columns)

      cond do
        parsed.title == "" ->
          {:noreply, socket}

        is_nil(column) ->
          {:noreply, put_flash(socket, :error, "Add a list to the board first.")}

        true ->
          attrs = ops |> swim_attrs() |> Map.merge(parsed.attrs) |> Map.put("title", parsed.title)

          case Boards.Cards.create_card(column, attrs) do
            {:ok, card} ->
              tags = board_tags(board, swim_tag_ids(ops) || []) ++ parsed.tags
              if tags != [], do: Boards.Cards.set_card_tags(card, Enum.uniq_by(tags, & &1.id))

              if parsed.comment,
                do:
                  Boards.Comments.add_comment(card, parsed.comment,
                    by: socket.assigns.current_user
                  )

              # `every: mon` (W-1802). A rule that parsed is one the series takes.
              if parsed.recurrence,
                do:
                  Slipdock.Recurrence.set(
                    card,
                    %{"rule" => parsed.recurrence},
                    socket.assigns.current_user
                  )

              # `snooze: mon` (W-1803): added, and asleep until then.
              if parsed[:snooze],
                do: Slipdock.Snooze.snooze(card, socket.assigns.current_user, parsed.snooze)

              if parent, do: Boards.PubSub.broadcast_tree(Boards.root_of_board(board.id))

              {:noreply,
               socket
               |> update(:form_key, &(&1 + 1))
               |> update(:quick_preview, &Map.delete(&1, form))
               |> push_event("quick_added", %{form: form})}

            {:error, _} ->
              {:noreply, put_flash(socket, :error, "Couldn't add that card.")}
          end
      end
    else
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  # Previews the commands recognised in a quick-add line as the user types.
  def handle_event("quick_add_change", %{"title" => title, "form" => form} = params, socket) do
    board = socket.assigns.board

    preview =
      with false <- String.trim(title) == "",
           {:ok, target, _} <- quick_add_target(board, params["parent_card"]),
           parsed <- quick_parse(socket, title, target),
           true <- Slipdock.QuickAdd.commands?(parsed) do
        parsed
      else
        _ -> nil
      end

    {:noreply,
     update(socket, :quick_preview, fn previews ->
       if preview, do: Map.put(previews, form, preview), else: Map.delete(previews, form)
     end)}
  end

  # A shift-click (the `shift` the click metadata in `app.js` adds) picks a
  # run of cards from the last one clicked (#2690, `Selection.pick/5`).
  def handle_event("open_card", %{"id" => id} = params, %{assigns: %{select_mode: true}} = socket) do
    case load_card(socket.assigns.board, Params.id(id)) do
      {:ok, %Card{stand_in_for_id: nil} = card} ->
        %{selected: selected, select_anchor: anchor, columns: columns} = socket.assigns
        shift? = Enum.member?([true, "true"], params["shift"])
        {selected, anchor} = Selection.pick(selected, anchor, columns, card.id, shift?)
        {:noreply, assign(socket, selected: selected, select_anchor: anchor)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("open_card", %{"id" => id}, socket) do
    case Boards.Cards.get_card(Params.id(id)) do
      %Card{stand_in_for_id: target} = stand_in when not is_nil(target) ->
        {:noreply, open_stand_in(socket, stand_in)}

      _ ->
        {:noreply, push_patch(socket, to: card_path(socket.assigns, id))}
    end
  end

  # A stand-in has nothing to show of its own, so it is dismissed rather than
  # archived: there is nothing in it to bring back.
  def handle_event("dismiss_stand_in", %{"id" => id}, socket) do
    with {:ok, %Card{stand_in_for_id: target} = stand_in} when not is_nil(target) <-
           writable_card(socket, id),
         {:ok, _} <- Boards.Cards.delete_card(stand_in) do
      {:noreply, reload_board(socket)}
    else
      _ -> {:noreply, put_flash(socket, :error, "That stand-in couldn't be dismissed.")}
    end
  end

  # A list holds cards and, sometimes, wiki pages placed on the board. The
  # drag sends back whichever it moved — a bare number for a card, `page-7`
  # for a page — and both land in the same ordering.
  #
  # `from` is the list the tab drew the item in. A tab whose view is stale (a
  # phone that slept with its socket down, #1921) can send a move for a card
  # that has since gone elsewhere, and Phoenix replays it on rejoin: moving it
  # anyway dragged done cards back into progress. So a `from` that isn't where
  # the item is now is refused and the tab redrawn. Every sender in this build
  # passes `from`; a push without one (a tab on an older bundle, which
  # `phx-track-static` reloads on rejoin) moves as it always did.
  def handle_event("move_card", %{"id" => id, "to" => to} = params, socket) do
    case Boards.Columns.item_ref(id) do
      {:card, card_id} ->
        move_board_card(socket, card_id, to, params)

      {:page, page_id} ->
        move_placed_page(socket, page_id, Params.id(to), params["before"], params["from"])

      nil ->
        {:noreply, socket}
    end
  end

  # The tile's body opens the page's panel; its document icon is a link and
  # goes straight to the page (see `SlipdockWeb.SlipdockComponents.doc_link/1`).
  def handle_event("open_page", %{"id" => id}, socket),
    do: {:noreply, push_patch(socket, to: page_panel_path(socket, id))}

  def handle_event("toggle_complete", %{"id" => id} = params, socket) do
    with {:ok, card} <- writable_card(socket, id) do
      user = socket.assigns.current_user
      toggled = Boards.Cards.toggle_completed(card, by: user, actor: Slipdock.Actor.web(user))
      {:noreply, socket |> refused(toggled) |> close_on_complete(params, toggled)}
    else
      _ -> {:noreply, put_flash(socket, :error, "You have read-only access to that card.")}
    end
  end

  ## Events: select mode -------------------------------------------------------

  def handle_event("toggle_select_mode", _, %{assigns: %{select_mode: true}} = socket),
    do: {:noreply, assign(socket, select_mode: false, selected: MapSet.new(), select_anchor: nil)}

  def handle_event("toggle_select_mode", _, socket) do
    if socket.assigns.can_write do
      {:noreply, enter_select_mode(socket)}
    else
      {:noreply, put_flash(socket, :error, "You have read-only access to this board.")}
    end
  end

  def handle_event("clear_selection", _, socket),
    do: {:noreply, assign(socket, selected: MapSet.new(), select_anchor: nil)}

  # The list header's select-all (#2690): the cards the list shows, all in
  # or all out.
  def handle_event("select_list", %{"id" => id}, %{assigns: %{select_mode: true}} = socket) do
    %{selected: selected, columns: columns} = socket.assigns
    {:noreply, assign(socket, selected: Selection.toggle_list(selected, columns, Params.id(id)))}
  end

  def handle_event("select_list", _, socket), do: {:noreply, socket}

  # The list ⋯ menu's Select all (#2702): select mode on, if it wasn't,
  # with every card the list shows added to what is already picked.
  def handle_event("select_all_in_list", %{"id" => id}, %{assigns: %{can_write: true}} = socket) do
    socket = if socket.assigns.select_mode, do: socket, else: enter_select_mode(socket)
    %{selected: selected, columns: columns} = socket.assigns
    {:noreply, assign(socket, selected: Selection.add_list(selected, columns, Params.id(id)))}
  end

  def handle_event("select_all_in_list", _, socket),
    do: {:noreply, put_flash(socket, :error, "You have read-only access to this board.")}

  def handle_event("bulk_apply", %{"action" => text}, socket) do
    %{current_user: user, board: board, selected: selected} = socket.assigns

    case BulkEdit.parse_action(text) do
      {:ok, action, verb} ->
        result = BulkEdit.apply(user, board, MapSet.to_list(selected), action)
        kind = if match?({:ok, %{failed: []}}, result), do: :info, else: :error

        {:noreply,
         socket
         |> assign(selected: MapSet.new(), select_anchor: nil)
         |> reload_board()
         |> put_flash(kind, BulkEdit.describe(result, verb))}

      # The menus' empty "Set…" and "Move to…" choices.
      :error ->
        {:noreply, socket}
    end
  end

  def handle_event("bulk_apply", _, socket), do: {:noreply, socket}

  def handle_event("validate_document", _, socket),
    do: {:noreply, drop_invalid_uploads(socket, :list_document)}

  # Marking a view, a list or a card a favourite. Personal, so read access is
  # enough, and nothing about the board changes — only this reader's own set,
  # which `/favourites` lists and the view switcher draws from.
  def handle_event("toggle_favourite", %{"kind" => kind, "id" => id}, socket) do
    user = socket.assigns.current_user

    with {:ok, kind} <- Favourites.kind(kind),
         id when is_integer(id) <- Params.id(id),
         {:ok, _} <- Favourites.toggle(user, kind, id) do
      {:noreply, assign(socket, favourites: Favourites.marks(user))}
    else
      _ -> {:noreply, socket}
    end
  end

  # What may be shared from here, by whom: a saved view, by the board's owner.
  # (The board is shared from its settings panel, a card from its own.)
  defp enter_select_mode(socket) do
    %{current_user: user, board: board} = socket.assigns

    assign(socket,
      select_mode: true,
      selected: MapSet.new(),
      select_anchor: nil,
      bulk_destinations: BulkEdit.destinations(user, board)
    )
  end

  defp share_target(%{assigns: %{can_manage: true, swim_view: %{} = view}}, "view"),
    do: {:ok, view}

  defp share_target(_, _), do: {:error, "You can't share that."}

  defp refresh_grants(socket, "view"),
    do: assign(socket, view_grants: Access.list_grants(socket.assigns.swim_view))

  # The views this board can switch to, for the "v" palette.
  defp assign_page_jumps(socket) do
    %{board: board, mode: mode, card_only: card_only, view_only: view_only} = socket.assigns

    jumps =
      if card_only or view_only do
        []
      else
        hidden = Slipdock.Boards.Board.hidden_views(board)

        for {m, suffix, label, icon, _title, key} <- view_tabs_list(),
            not Enum.member?(hidden, m) do
          %{
            key: key,
            label: label,
            icon: icon,
            patch: "/boards/#{board.id}#{suffix}",
            # Visualise is a page of its own, not a mode of this one.
            navigate: m == :visualise,
            current: m == mode
          }
        end
      end

    assign(socket, page_jumps: jumps)
  end

  ## Render -------------------------------------------------------------------

  # The previous/next stepping a dated view's toolbar offers.
  defp view_nav(%{mode: :timeline, timeline: timeline}),
    do: Map.take(timeline, [:title, :prev, :next])

  defp view_nav(%{mode: :calendar, calendar: calendar}),
    do: Map.take(calendar, [:title, :prev, :next])

  defp view_nav(_assigns), do: nil

  @impl true
  def render(assigns) do
    assigns = assign(assigns, focus_title: Keyboard.focus_title(assigns.columns, assigns.focus))

    ~H"""
    <Layouts.app
      flash={@flash}
      current_user={@current_user}
      alerts={@alerts}
      waiting_count={@waiting_count}
      alerts_open={@alerts_open}
      quick_add={@quick_add}
      shortcuts={@shortcuts}
      viewport={@viewport}
      nav_active={:boards}
      page_jumps={@page_jumps}
    >
      <:subnav>
        <.board_nav
          board={@board}
          ancestry={@ancestry}
          paths={@paths}
          can_manage={@can_manage}
          can_write={@can_write}
          waiting_count={@waiting_tree.count}
        />
      </:subnav>
      <:menu :if={!@card_only and (@ai? or !@view_only)}>
        <.board_menu
          code={@board.code}
          paths={@paths}
          can_manage={@can_manage}
          card_only={@card_only}
          view_only={@view_only}
          ai?={@ai?}
          rules={@rules}
          inbound={@inbound}
          waiting_muted={if @current_user, do: @waiting_muted, else: :none}
        />
      </:menu>

      <%!-- Every view but the board's own: the same toolbar, then the view. --%>
      <.mode_view
        :if={@mode != :board and !@card_only}
        mode={@mode}
        board={@board}
        swim={@swim}
        swim_view={@swim_view}
        swim_dirty={@swim_dirty}
        grid={@grid}
        nav={view_nav(assigns)}
        form_key={@form_key}
        can_write={@can_write}
        can_manage={@can_manage}
        view_only={@view_only}
        allowed_views={@allowed_views}
        view_grants={@view_grants}
        groups={@groups}
        share_key={@share_key}
        favourites={@favourites}
        card_view_names={@card_view_names}
        paths={@paths}
        card_only={@card_only}
        sprint_of={@sprint_of}
        ai?={@ai?}
        rules={@rules}
        inbound={@inbound}
        pauses={@pauses}
        release={@release}
        waiting_muted={@waiting_muted}
        narrow?={@narrow?}
        table_rows={@table_rows}
        swim_collapsed={@swim_collapsed}
        assignable={@assignable}
        can_edit_fields={@can_edit_fields}
        focus_field={@focus_field}
        quick_preview={@quick_preview}
        timeline={@timeline}
        outline={@outline}
        outline_adding={@outline_adding}
        outline_page={@outline_page}
        prioritise={@prioritise}
        narrative={@narrative}
        current_user={@current_user}
        calendar={@calendar}
        cal_expanded={@cal_expanded}
        swim_adding={@swim_adding}
        zone={@zone}
      />

      <div
        :if={@card_only}
        class="flex h-full items-center justify-center p-8 text-center text-base-content/60"
      >
        <p>You have access to a single card on this board.</p>
      </div>

      <.kanban
        :if={@mode == :board and !@card_only}
        card_view_names={@card_view_names}
        board={@board}
        pulse={@pulse}
        dora={@dora}
        right_now={@right_now}
        pauses={@pauses}
        release={@release}
        waiting_muted={@waiting_muted}
        waiting_filter={@waiting_filter}
        columns={@columns}
        filters={@filters}
        filtering={@filtering}
        page_hit={@page_hit}
        card_hit={@card_hit}
        swim={@swim}
        swim_view={@swim_view}
        swim_dirty={@swim_dirty}
        form_key={@form_key}
        can_write={@can_write}
        can_manage={@can_manage}
        view_only={@view_only}
        view_grants={@view_grants}
        groups={@groups}
        share_key={@share_key}
        favourites={@favourites}
        narrow?={@narrow?}
        renaming_column={@renaming_column}
        focus={@focus}
        adding_to={@adding_to}
        adding_column={@adding_column}
        uploads={@uploads}
        select_mode={@select_mode}
        zone={@zone}
        revealed_snoozed={@revealed_snoozed}
        selected={@selected}
        search_layout={@search_layout}
        result_folds={@result_folds}
      >
        <:toolbar_actions>
          <.board_actions
            board={@board}
            paths={@paths}
            can_manage={@can_manage}
            can_write={@can_write}
            card_only={@card_only}
            view_only={@view_only}
            sprint_of={@sprint_of}
            ai?={@ai?}
            rules={@rules}
            inbound={@inbound}
            waiting_muted={if @current_user, do: @waiting_muted, else: :none}
          />
        </:toolbar_actions>
      </.kanban>

      <SnoozeEvents.snooze_picker :if={@snoozing} snoozing={@snoozing} />

      <.bulk_bar
        :if={@select_mode and @mode == :board and !@card_only}
        selected={@selected}
        tags={@board.tags}
        destinations={@bulk_destinations}
      />

      <.board_hooks
        mode={@mode}
        card_only={@card_only}
        can_write={@can_write}
        focus={@focus}
      />

      <.focus_toast :if={@focus} focus={@focus} focus_title={@focus_title} />

      <.live_component
        :if={@ai? and !@card_only}
        module={SlipdockWeb.AIChatComponent}
        id="page-ai"
        layout="drawer"
        title={"Chat about #{@board.name}"}
        source={ai_source(@mode, @board, @columns, @swim, @card, @users, @perm, @current_user)}
        current_user={@current_user}
        can_write={@can_write}
      />
      <.card_panels
        panel={@panel}
        card={@card}
        moving_board={@moving_board}
        sprint_picking={@sprint_picking}
        snoozing={@snoozing}
        page_id={@page_id}
        card_view={assigns[:card_view]}
        board={@board}
        current_user={@current_user}
        swim={@swim}
        swim_view={@swim_view}
        mode={@mode}
        swim_query={@swim_query}
        assignable={@assignable}
        mention_people={@mention_people}
        paths={@paths}
        templates={@templates}
        groups={@groups}
        favourites={@favourites}
        ai?={@ai?}
        ancestry={@ancestry}
        waiting_tree={@waiting_tree}
        card_only={@card_only}
        card_at={@card_at}
        narrow?={@narrow?}
      />
      <.side_panels
        panel={@panel}
        card={@card}
        board={@board}
        current_user={@current_user}
        can_write={@can_write}
        can_manage={@can_manage}
        inbound={@inbound}
        paths={@paths}
        archive_query={@archive_query}
        ai?={@ai?}
        groups={@groups}
        settings_tab={@settings_tab}
      />
    </Layouts.app>
    """
  end

  defp move_board_card(socket, card_id, to, params) do
    board = socket.assigns.board

    with {:ok, card} <- load_card(board, card_id),
         %Column{} = column <- board_column(socket, to) do
      if moved_since_drawn?(params["from"], card.column_id) do
        {:noreply, moved_since_drawn(socket)}
      else
        moved =
          Boards.Cards.move_card(card.id, column.id, params["before"],
            actor: Slipdock.Actor.web(socket.assigns.current_user)
          )

        {:noreply, refused(socket, moved)}
      end
    else
      _ -> {:noreply, socket}
    end
  end

  defp waiting_muted(nil, _board), do: nil
  defp waiting_muted(user, board), do: Slipdock.Work.muted_by(user, board)

  defp mode_view(assigns) do
    ~H"""
    <div class="flex h-full flex-col">
      <.swim_toolbar
        mode={@mode}
        board={@board}
        config={@swim}
        view={@swim_view}
        dirty={@swim_dirty}
        grid={@grid}
        nav={@nav}
        form_key={@form_key}
        can_write={@can_write}
        can_manage={@can_manage}
        view_only={@view_only}
        allowed_views={@allowed_views}
        view_grants={@view_grants}
        groups={@groups}
        share_key={@share_key}
        favourites={@favourites}
        card_view_names={@card_view_names}
      >
        <:leading>
          <.view_tabs
            :if={!@view_only}
            board={@board}
            mode={@mode}
            view={@swim_view}
            marks={@favourites}
          />
        </:leading>
        <%!-- This board's own buttons sit at the end of its toolbar, right
              of Views (#1133): the header's top row is the app's alone. --%>
        <:trailing>
          <.board_actions
            board={@board}
            paths={@paths}
            can_manage={@can_manage}
            can_write={@can_write}
            card_only={@card_only}
            view_only={@view_only}
            sprint_of={@sprint_of}
            ai?={@ai?}
            rules={@rules}
            inbound={@inbound}
          />
        </:trailing>
      </.swim_toolbar>
      <.pause_banner pauses={@pauses} can_manage={@can_manage} />
      <.release_banner release={@release} can_manage={@can_manage} />
      <.muted_banner waiting_muted={@waiting_muted} board_id={@board.id} />
      <div class="min-h-0 flex-1">
        <.mode_view_body
          mode={@mode}
          narrow?={@narrow?}
          board={@board}
          swim={@swim}
          table_rows={@table_rows}
          swim_collapsed={@swim_collapsed}
          can_write={@can_write}
          assignable={@assignable}
          can_edit_fields={@can_edit_fields}
          focus_field={@focus_field}
          quick_preview={@quick_preview}
          timeline={@timeline}
          outline={@outline}
          outline_adding={@outline_adding}
          outline_page={@outline_page}
          prioritise={@prioritise}
          can_manage={@can_manage}
          narrative={@narrative}
          swim_view={@swim_view}
          ai?={@ai?}
          current_user={@current_user}
          calendar={@calendar}
          cal_expanded={@cal_expanded}
          swim_adding={@swim_adding}
          form_key={@form_key}
          grid={@grid}
          favourites={@favourites}
          zone={@zone}
        />
      </div>
    </div>
    """
  end

  defp mode_view_body(assigns) do
    ~H"""
    <.table_view
      :if={@mode == :table}
      narrow={@narrow?}
      board={@board}
      config={@swim}
      rows={@table_rows}
      collapsed={@swim_collapsed}
      can_write={@can_write}
      assignable={@assignable}
      can_edit_fields={@can_edit_fields}
      focus_field={@focus_field}
      quick_preview={@quick_preview}
    />
    <.timeline_view
      :if={@mode == :timeline}
      narrow={@narrow?}
      board={@board}
      config={@swim}
      timeline={@timeline}
      collapsed={@swim_collapsed}
      can_write={@can_write}
    />
    <.outline_view
      :if={@mode == :outline}
      board={@board}
      config={@swim}
      outline={@outline}
      collapsed={@swim_collapsed}
      can_write={@can_write}
      quick_preview={@quick_preview}
      adding={@outline_adding}
      page={@outline_page}
    />
    <.prioritise_view
      :if={@mode == :prioritise}
      narrow={@narrow?}
      config={@swim}
      prioritise={@prioritise}
      can_write={@can_write}
      can_manage={@can_manage}
    />
    <.narrative_view
      :if={@mode == :narrative}
      board={@board}
      config={@swim}
      narrative={@narrative}
      collapsed={@swim_collapsed}
      view_name={@swim_view && @swim_view.name}
      ai={@ai?}
      current_user={@current_user}
    />
    <.calendar_view
      :if={@mode == :calendar}
      narrow={@narrow?}
      board={@board}
      config={@swim}
      calendar={@calendar}
      expanded={@cal_expanded}
      collapsed={@swim_collapsed}
      adding={@swim_adding}
      form_key={@form_key}
      can_write={@can_write}
    />
    <.swim_grid
      :if={@mode == :swimlanes}
      narrow={@narrow?}
      board={@board}
      grid={@grid}
      config={@swim}
      collapsed={@swim_collapsed}
      adding={@swim_adding}
      form_key={@form_key}
      can_write={@can_write}
      favourites={@favourites}
      zone={@zone}
    />
    """
  end

  defp board_hooks(assigns) do
    ~H"""
    <div id="display-prefs" phx-hook="DisplayPrefs" class="hidden"></div>

    <div
      id="board-keys"
      phx-hook="BoardKeys"
      data-board={to_string(@mode == :board and !@card_only)}
      data-move={to_string(@mode == :board and @can_write and !@card_only)}
      data-focus={@focus && if(@focus.holding?, do: "hold", else: "point")}
      class="hidden"
    >
    </div>

    <%!-- Asks now and then whether the page has missed a change, and says
          so when the connection stops answering (#2918,
          `assets/js/board_resync.js`). Ignored by patches: the notice is
          the browser's to show, and only a reconnect hides it. --%>
    <div id="board-resync" phx-hook="BoardResync" phx-update="ignore">
      <div
        id="board-stale"
        data-stale-notice
        role="status"
        hidden
        class="pointer-events-none fixed inset-x-0 top-3 z-50 flex justify-center px-4"
      >
        <div
          class="kanban-toast-in flex w-fit max-w-full items-center gap-3 rounded-box bg-base-100 p-3.5 text-sm text-base-content shadow-xl ring-1 ring-base-content/10"
          style="pointer-events: auto"
        >
          <.icon name="hero-exclamation-triangle" class="size-5 shrink-0 text-warning" />
          <p class="min-w-0 flex-1">
            This board may be out of date: its connection stopped answering. Trying again…
          </p>
          <a href="" id="board-stale-reload" class="btn btn-primary btn-sm">Reload</a>
        </div>
      </div>
    </div>
    """
  end

  defp card_panels(assigns) do
    ~H"""
    <%!-- The move picker stands in for the card while it is open: two
          full-screen modals on a phone is one too many, and the card's own
          click-away would fire on every tap inside the picker. Closing the
          picker brings the card back, because the panel never changed. The
          Snooze… picker (W-1803) stands in for it the same way. --%>
    <%!-- A placed wiki page's panel: everything a card's sidebar sets, for
          a document. Opened by clicking the tile's body; the document
          itself is one click on the tile's icon. --%>
    <.live_component
      :if={@page_id}
      module={SlipdockWeb.BoardLive.PageComponent}
      id="page-panel"
      page_id={@page_id}
      board={@board}
      users={@assignable}
      current_user={@current_user}
      close_path={@paths.close}
    />
    <.live_component
      :if={
        @panel == :card and not is_nil(@card) and not @moving_board and not @sprint_picking and
          is_nil(@snoozing)
      }
      module={SlipdockWeb.BoardLive.CardComponent}
      id="card-panel"
      card={@card}
      card_view={@card_view}
      board={@board}
      current_user={@current_user}
      swim={@swim}
      swim_view={@swim_view}
      mode={@mode}
      swim_query={@swim_query}
      users={@assignable}
      mention_people={@mention_people}
      close_path={@paths.close}
      tags_path={@paths.tags}
      templates={@templates}
      groups={@groups}
      favourites={@favourites}
      ai?={@ai?}
      parent={List.last(@ancestry)}
      waiting={Slipdock.Work.Tree.of(@waiting_tree, @card.id)}
      close_navigate={@card_only}
      at={@card_at}
      narrow?={@narrow?}
    />
    """
  end

  defp side_panels(assigns) do
    ~H"""
    <.live_component
      :if={@can_write}
      module={SlipdockWeb.BoardLive.ColumnComponent}
      id="column-settings"
      board={@board}
      current_user={@current_user}
    />
    <.live_component
      module={SlipdockWeb.BoardLive.MoveBoardComponent}
      id="move-board"
      current_user={@current_user}
      open_card_id={@panel == :card && @card && @card.id}
    />
    <.live_component
      :if={@inbound}
      module={SlipdockWeb.InboundAddressesComponent}
      id="board-inbound"
      board={@board}
      current_user={@current_user}
    />
    <.live_component
      module={SlipdockWeb.BoardLive.SprintComponent}
      id="sprints"
      board={@board}
      current_user={@current_user}
    />
    <.live_component
      :if={@panel == :tags}
      module={SlipdockWeb.BoardLive.TagsComponent}
      id="tags"
      board={@board}
      current_user={@current_user}
      close_path={@paths.close}
    />
    <.live_component
      :if={@panel == :activity}
      module={SlipdockWeb.BoardLive.ActivityComponent}
      id="activity"
      board={@board}
      current_user={@current_user}
      close_path={@paths.close}
    />
    <.live_component
      :if={@panel == :archive}
      module={SlipdockWeb.BoardLive.ArchiveComponent}
      id="archive"
      board={@board}
      query={@archive_query}
      current_user={@current_user}
      close_path={@paths.close}
    />
    <.live_component
      :if={@panel == :automations and @can_manage}
      module={SlipdockWeb.BoardLive.AutomationsComponent}
      id="automations"
      board={@board}
      current_user={@current_user}
      ai?={@ai?}
      close_path={@paths.close}
    />
    <.live_component
      :if={@panel == :settings and @can_manage}
      module={SlipdockWeb.BoardLive.SettingsComponent}
      id="settings"
      board={@board}
      current_user={@current_user}
      groups={@groups}
      tab={@settings_tab}
      close_path={@paths.close}
    />
    """
  end
end

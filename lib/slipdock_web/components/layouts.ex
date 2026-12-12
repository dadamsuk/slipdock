defmodule SlipdockWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use SlipdockWeb, :html

  embed_templates "layouts/*"

  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :current_user, :any, default: nil

  attr :alerts, :list,
    default: nil,
    doc: "alerts raised by automation rules (see SlipdockWeb.AlertsHook); nil hides the section"

  attr :alerts_open, :boolean, default: false, doc: "whether the alerts section is expanded"

  attr :waiting_count, :integer,
    default: 0,
    doc:
      "how many things wait on the signed-in person (see SlipdockWeb.AlertsHook); shown beside My work when not 0"

  attr :quick_add, :map,
    default: nil,
    doc: "the quick add box's state (see SlipdockWeb.QuickAddHook); nil hides it"

  attr :shortcuts, :map,
    default: nil,
    doc: "the keyboard shortcut state (see SlipdockWeb.ShortcutsHook); nil turns the keys off"

  attr :page_jumps, :list,
    default: [],
    doc: "places on this page the \"v\" key can jump to: %{key, label, icon, patch}"

  attr :viewport, :integer,
    default: nil,
    doc: "the window width the server last heard about (see SlipdockWeb.ViewportHook)"

  attr :nav_active, :atom,
    default: nil,
    doc:
      "which place in the navigation this page is, marked in the avatar menu: :boards, :work, :world, :favourites, :wiki, :vaults, :search, :ask, :templates, :groups, :tools, :skills, :agent, :account, or an admin page (:overview, :users, :tool_listings, :config)"

  attr :wordmark, :boolean,
    default: false,
    doc:
      "show the Slipdock name beside the mark while signed in, on a page with no board name to make room for"

  slot :inner_block, required: true
  slot :nav, doc: "content rendered in the header next to the brand"
  slot :actions, doc: "content rendered on the right side of the header"

  slot :subnav,
    doc:
      "the left of a second header row, for what belongs to this board: its name, where it sits"

  slot :subactions, doc: "the right of the second header row: this board's own buttons"

  slot :menu,
    doc:
      "this page's own entries (`<li>`s) for the phone's navigation menu, above the app's; the desktop keeps them in the header"

  def app(assigns) do
    ~H"""
    <div class="flex h-dvh flex-col bg-base-200">
      <%!-- One row on a laptop or wider, two on a tablet, one again on a
            phone. The rows are real boxes between sm and lg; on either side
            both are display: contents, so their pieces line up in the
            header's own row — the mark, the board, its buttons, then the
            app's — without anything being rendered twice. A phone keeps
            only the board, the finder and the palette up here: the avatar
            menu and the page's menu are the floating navigation's Menu. --%>
      <header class="flex h-12 shrink-0 flex-row items-center gap-2 border-b border-base-300 bg-base-100 px-3 sm:h-auto sm:flex-col sm:items-stretch sm:gap-0 sm:px-0 lg:h-12 lg:flex-row lg:items-center lg:gap-3 lg:px-4">
        <div
          id="topbar"
          class="contents sm:flex sm:h-12 sm:shrink-0 sm:items-center sm:gap-3 sm:px-4 lg:contents"
        >
          <.link
            navigate={~p"/"}
            class="order-1 flex shrink-0 items-center gap-2 rounded-lg px-1.5 py-1 font-semibold tracking-tight hover:bg-base-200"
            title="All boards (h)"
            aria-label="All boards (h)"
          >
            <.brand_mark />
            <%!-- Signed in, the mark is enough: the wordmark took the room the
                board's own name needed. A page without one (the home page)
                asks for the name back. --%>
            <.brand_wordmark
              :if={!@current_user || @wordmark}
              class="hidden h-4 sm:inline-flex"
            />
          </.link>
          <%!-- From lg up the app's places are links you can see (#1713),
                not entries in the avatar menu: Boards, My work and Wiki, the
                current one marked. Below lg the row has no room, and the
                avatar menu and the phone's Menu keep them. --%>
          <.primary_nav :if={@current_user} active={@nav_active} />
          <%!-- With nothing of its own and a board below, this is only the
                spacer that pushes the tablet's first row apart; on one row
                the board's name is the spacer. --%>
          <div class={[
            "order-2 min-w-0 flex-1 items-center gap-2",
            if(@nav == [] && @subnav != [], do: "hidden sm:flex lg:hidden", else: "flex")
          ]}>
            {render_slot(@nav)}
          </div>
          <%!-- The app's own buttons, the same on every page and in the same
                order: make, find, ask, come back to, what needs you, you. A
                page's own buttons come first, ruled off from these on a
                laptop where the board's sit on the same row. --%>
          <div class="order-5 flex shrink-0 items-center gap-1">
            <div
              :if={@actions != []}
              class="flex items-center gap-1 sm:border-r sm:border-base-300 sm:pr-2"
            >
              {render_slot(@actions)}
            </div>
            <.header_links :if={@quick_add} links={@quick_add.links} />
            <%!-- From lg up, search is a field you can see (#1713): it opens
                Search everything, where Ask is the other half of the toggle.
                Below lg the magnifying glass and the sparkles stay. --%>
            <.link
              :if={@current_user}
              id="search-field"
              navigate={~p"/search"}
              aria-current={@nav_active in [:search, :ask] && "page"}
              class="hidden h-8 w-56 items-center gap-2 rounded-field border border-base-300 bg-base-200/40 px-2.5 text-sm text-base-content/50 transition-colors hover:border-base-content/30 hover:text-base-content/80 lg:flex xl:w-64"
              title="Search everything (Shift-Alt-S)"
              aria-label="Search everything (Shift-Alt-S)"
            >
              <.icon name="hero-magnifying-glass" class="size-4 shrink-0" />
              <span class="min-w-0 flex-1 truncate">Search or ask…</span>
              <kbd class="shrink-0 rounded border border-base-content/20 bg-base-100 px-1 font-mono text-2xs">
                ⇧⌥S
              </kbd>
            </.link>
            <.quick_add_bar :if={@quick_add} quick_add={@quick_add} />
            <%!-- From lg up, Quick note is inside quick add's panel. --%>
            <.icon_button
              :if={@quick_add}
              id="quick-note-open"
              label="Quick note"
              key="Shift-Alt-N"
              icon="hero-pencil-square"
              phx-click={JS.push("toggle", target: "#quick-note")}
              class="hidden sm:inline-flex lg:hidden"
            />
            <%!-- Ctrl-O and Ctrl-P on a desktop; on a phone there is no Ctrl, and
                the card finder is the fastest way to a card on a screen that
                shows one list at a time. Same two panels, same two events. --%>
            <.icon_button
              :if={@shortcuts}
              id="finder-open"
              label="Find a card"
              key="Ctrl-O"
              icon="hero-magnifying-glass"
              phx-click="shortcut_panel"
              phx-value-panel="find"
              class="sm:hidden"
            />
            <.icon_button
              :if={@shortcuts}
              id="commands-open"
              label="Commands"
              key="Ctrl-P"
              icon="hero-bolt"
              phx-click="shortcut_panel"
              phx-value-panel="command"
              class="sm:hidden"
            />
            <%!-- Deep search and Ask are two halves of the same thing — find it
                yourself, or have the assistant find it and answer — so they sit
                together, left of the heart, on a tablet. From lg up the search
                field stands for both. The magnifying glass on a phone is the
                card finder, which is a different job: that one jumps to a card
                you can already name. --%>
            <.icon_link
              :if={@current_user}
              id="search-link"
              navigate={~p"/search"}
              on={@nav_active == :search}
              label="Search everything"
              key="Shift-Alt-S"
              icon="hero-magnifying-glass"
              class="hidden sm:inline-flex lg:hidden"
            />
            <.icon_link
              :if={@current_user}
              id="ask-link"
              navigate={~p"/ask"}
              on={@nav_active == :ask}
              label="Ask about everything"
              key="Shift-Alt-A"
              icon="hero-sparkles"
              class="hidden sm:inline-flex lg:hidden"
            />
            <%!-- The phone keeps Favourites in its floating navigation; from a
                tablet up the heart sits here, right of quick add, so the
                handful of things you go back to all day are one click rather
                than a hunt through the avatar menu, which leaves it out. --%>
            <.icon_link
              :if={@current_user}
              id="favourites-link"
              navigate={~p"/favourites"}
              on={@nav_active == :favourites}
              label="Favourites"
              key="Shift-Alt-F"
              icon="hero-heart"
              class="hidden sm:inline-flex"
            />
            <%!-- What is waiting on you (#1118): only there when something is,
                so a person with nothing to answer sees the header as it was.
                From lg up its count is folded into the bell's badge, and the
                alerts panel leads with it. --%>
            <.link
              :if={@current_user && @waiting_count > 0}
              id="waiting-link"
              navigate={~p"/work"}
              class="btn btn-ghost btn-sm hidden gap-1 px-2 sm:inline-flex lg:hidden"
              aria-label={"#{@waiting_count} waiting on you (My work)"}
              title={"#{@waiting_count} waiting on you (My work)"}
            >
              <.icon name="hero-hand-raised" class="size-4" />
              <span
                id="waiting-count"
                class="min-w-5 rounded-full bg-warning px-1.5 text-xs font-semibold leading-5 text-warning-content"
              >
                {@waiting_count}
              </span>
            </.link>
            <.alerts_bar
              :if={@alerts}
              alerts={@alerts}
              open={@alerts_open}
              waiting_count={if @current_user, do: @waiting_count, else: 0}
            />
            <.theme_toggle :if={!@current_user} />
            <div
              :if={@current_user}
              id="account-menu"
              class="dropdown dropdown-end ml-1 hidden sm:block"
            >
              <div
                tabindex="0"
                role="button"
                class="flex cursor-pointer rounded-full"
                title={"#{Slipdock.Accounts.User.display_name(@current_user)}: account menu"}
                aria-label={"#{Slipdock.Accounts.User.display_name(@current_user)}: account menu"}
              >
                <SlipdockWeb.SlipdockComponents.avatar user={@current_user} size="md" />
              </div>
              <ul
                tabindex="0"
                class="menu dropdown-content z-40 mt-2 max-h-[calc(100dvh-4rem)] w-64 flex-nowrap overflow-y-auto rounded-box bg-base-100 p-1 text-sm shadow-lg ring-1 ring-base-content/10"
              >
                <li class="menu-title truncate">
                  {Slipdock.Accounts.User.display_name(@current_user)}
                </li>
                <.account_menu_items current_user={@current_user} active={@nav_active} />
              </ul>
            </div>
          </div>
        </div>

        <%!-- On a tablet, a second row rather than one crowded one: the line
              above is the same on every page, this one is about the board you
              are on, so its name has the width to be read. A phone has shed
              enough from the line above to fit it there. --%>
        <div
          :if={@subnav != [] or @subactions != []}
          id="subheader"
          class="contents sm:flex sm:h-11 sm:shrink-0 sm:items-center sm:gap-3 sm:border-t sm:border-base-300 sm:px-4 lg:contents"
        >
          <div class="order-3 flex min-w-0 flex-1 items-center gap-2">
            {render_slot(@subnav)}
          </div>
          <div
            :if={@subactions != []}
            class="order-4 flex shrink-0 items-center gap-1 lg:border-r lg:border-base-300 lg:pr-2"
          >
            {render_slot(@subactions)}
          </div>
        </div>
      </header>

      <%!-- On a phone the floating dock sits over the bottom-left corner, so
            the page stops short of it (#1717): the padding is the button's
            height, its distance from the edge and a gap. Whatever scrolls
            inside the page then ends above the dock, never under it. --%>
      <main class={[
        "min-h-0 flex-1",
        @current_user && "max-sm:pb-[calc(5.25rem+env(safe-area-inset-bottom))]"
      ]}>
        {render_slot(@inner_block)}
      </main>

      <.live_component
        :if={@quick_add && @current_user}
        module={SlipdockWeb.QuickNoteComponent}
        id="quick-note"
        current_user={@current_user}
      />

      <.mobile_bar
        :if={@current_user}
        current_user={@current_user}
        active={@nav_active}
        quick_add={@quick_add}
        alerts={@alerts}
        alerts_open={@alerts_open}
        waiting_count={@waiting_count}
      >
        <:menu :if={@menu != []}>{render_slot(@menu)}</:menu>
      </.mobile_bar>

      <div id="viewport" phx-hook="Viewport" data-width={@viewport} class="hidden"></div>

      <%!-- Desktop toasts (#2101): `SlipdockWeb.NotifyHook` pushes them, and
            the hook shows one only with this browser's toggle on. --%>
      <div
        :if={@current_user}
        id="desktop-notify"
        phx-hook="DesktopNotify"
        data-user-id={@current_user.id}
        class="hidden"
      >
      </div>

      <div
        :if={@shortcuts}
        id="keys"
        phx-hook="Keys"
        data-views={to_string(@page_jumps != [])}
        class="hidden"
      >
      </div>
      <.shortcut_palette
        :if={@shortcuts && @shortcuts.panel}
        shortcuts={@shortcuts}
        jumps={@page_jumps}
      />

      <.flash_group flash={@flash} />
    </div>
    """
  end

  @doc """
  What a header button's tooltip and `aria-label` say: its name, and its key
  when it has one (#1713). One wording everywhere, so the key is always found
  in the same place.
  """
  def header_tip(label, nil), do: label
  def header_tip(label, key), do: "#{label} (#{key})"

  attr :active, :atom, default: nil, doc: "the page's place in the navigation"

  @doc """
  The app's three places as text links, from lg up (#1713): Boards, My work
  and Wiki, the one you are in marked with `aria-current`. Below lg they are
  in the avatar menu and the phone's Menu instead.
  """
  def primary_nav(assigns) do
    ~H"""
    <nav
      id="primary-nav"
      aria-label="Primary"
      class="order-1 hidden shrink-0 items-center gap-0.5 lg:flex"
    >
      <.primary_link
        :for={{place, path, label} <- primary_places()}
        on={@active == place}
        navigate={path}
        id={"primary-nav-#{place}"}
      >
        {label}
      </.primary_link>
    </nav>
    """
  end

  defp primary_places do
    [
      {:boards, ~p"/", "Boards"},
      {:work, ~p"/work", "My work"},
      {:world, ~p"/world", "At a glance"},
      {:wiki, ~p"/wiki", "Wiki"}
    ]
  end

  attr :id, :string, required: true
  attr :navigate, :string, required: true
  attr :on, :boolean, default: false
  slot :inner_block, required: true

  defp primary_link(assigns) do
    ~H"""
    <.link
      id={@id}
      navigate={@navigate}
      aria-current={@on && "page"}
      class={[
        "rounded-field px-2.5 py-1.5 text-sm font-medium transition-colors",
        if(@on,
          do: "bg-primary/10 text-primary",
          else: "text-base-content/70 hover:bg-base-200 hover:text-base-content"
        )
      ]}
    >
      {render_slot(@inner_block)}
    </.link>
    """
  end

  attr :id, :string, default: nil
  attr :label, :string, required: true, doc: "what it does, said by its tooltip and aria-label"
  attr :key, :string, default: nil, doc: "its keyboard shortcut, if it has one"
  attr :icon, :string, required: true
  attr :class, :any, default: nil
  attr :rest, :global, include: ~w(phx-click phx-value-panel)

  # An icon-only header button: its tooltip and aria-label name it and its key.
  defp icon_button(assigns) do
    ~H"""
    <button
      type="button"
      id={@id}
      class={["btn btn-ghost btn-sm btn-square", @class]}
      aria-label={header_tip(@label, @key)}
      title={header_tip(@label, @key)}
      {@rest}
    >
      <.icon name={@icon} class="size-5" />
    </button>
    """
  end

  attr :id, :string, required: true
  attr :navigate, :string, required: true
  attr :on, :boolean, default: false
  attr :label, :string, required: true
  attr :key, :string, default: nil
  attr :icon, :string, required: true
  attr :class, :any, default: nil

  # The same, for a header icon that goes somewhere, marked when you are there.
  defp icon_link(assigns) do
    ~H"""
    <.link
      id={@id}
      navigate={@navigate}
      aria-current={@on && "page"}
      class={["btn btn-ghost btn-sm btn-square", @on && "bg-base-200 text-primary", @class]}
      aria-label={header_tip(@label, @key)}
      title={header_tip(@label, @key)}
    >
      <.icon name={@icon} class="size-4" />
    </.link>
    """
  end

  attr :current_user, :any, required: true
  attr :active, :atom, default: nil
  attr :quick_add, :map, default: nil
  attr :alerts, :list, default: nil
  attr :alerts_open, :boolean, default: false
  attr :waiting_count, :integer, default: 0
  slot :menu, doc: "the page's own menu entries, above the app's"

  @doc """
  The phone's navigation: one round button in the bottom-left corner that
  flies the app's five places out along the bottom edge when tapped.

  On a desktop this navigation lives in the avatar menu and the header — two
  taps up in the far corner, which on a phone is both a stretch and a hunt.
  Down here My work, Favourites and Alerts are two taps, and **Add** sits in
  the middle of the row where the thumb already is, because putting a card
  somewhere is the thing people open this app on a phone to do.

  It used to be a bar across the whole bottom of the screen, there all the
  time and taking a strip of every page for it (#354). Now the page runs to
  the bottom edge and the button floats over its corner. Tapping it again,
  or anywhere else, folds the row back up; opening and closing is all in the
  browser, so it costs no round trip. While the row is folded the button
  carries a dot when there are alerts waiting, since the bell's count is out
  of sight.

  **Menu**, first in the row, is both of the header's menus in one: the
  page's own (a board's sharing, tags, settings, its AI chat) and then the
  avatar's, which starts with Boards.

  The button and the row carry the home indicator's safe area in their
  distance from the bottom edge.

  When the corner covers something, the button can be dragged out of the way
  (#1130): it settles against the nearer side at the height it was dropped,
  and the row and the Menu open away from the edges. Where it was put is the
  browser's to remember (`DockDrag` in `assets/js/dock_drag.js`).
  """
  def mobile_bar(assigns) do
    ~H"""
    <nav
      id="mobile-bar"
      aria-label="Main"
      phx-hook="DockDrag"
      phx-click-away={close_mobile_dock()}
      class="group/bar fixed bottom-[calc(1rem+env(safe-area-inset-bottom))] left-3 z-40 flex items-end gap-2 data-[side=right]:flex-row-reverse sm:hidden"
    >
      <button
        type="button"
        id="mobile-fab"
        phx-click={toggle_mobile_dock()}
        aria-expanded="false"
        aria-controls="mobile-dock"
        aria-label="Navigation"
        class="group relative flex size-14 shrink-0 touch-none select-none items-center justify-center rounded-full bg-primary text-primary-content shadow-lg ring-1 ring-base-content/10 group-data-dragging/bar:scale-110 group-data-dragging/bar:shadow-xl"
      >
        <.icon name="hero-squares-2x2" class="size-6 group-aria-expanded:hidden" />
        <.icon name="hero-x-mark" class="hidden size-6 group-aria-expanded:block" />
        <span
          :if={@alerts not in [nil, []]}
          id="mobile-fab-alert"
          class={[
            "absolute right-0.5 top-0.5 size-3 rounded-full ring-2 ring-base-100 group-aria-expanded:hidden",
            alert_tint(@alerts)
          ]}
        ></span>
      </button>
      <div
        id="mobile-dock"
        class="hidden h-14 items-stretch rounded-full bg-base-100 px-1 shadow-lg ring-1 ring-base-content/10"
      >
        <%!-- Opened by a tap, not by focus (#1130): a CSS dropdown opens on a
              focused trigger and stays open while focus is inside it, but
              Safari on a phone neither reliably focuses a tapped div nor
              focuses a tapped link, so the menu would not open, or would
              close under the finger before its entry took the tap. --%>
        <div id="mobile-menu" class="relative flex w-14 shrink-0">
          <button
            type="button"
            id="mobile-menu-button"
            phx-click={toggle_mobile_menu()}
            aria-expanded="false"
            aria-controls="mobile-menu-list"
            aria-label="Menu"
            class="flex w-full cursor-pointer flex-col items-center justify-center gap-1 text-base-content/60 aria-expanded:text-primary"
          >
            <.icon name="hero-bars-3" class="size-5" />
            <span class="text-[0.625rem] font-medium leading-none">Menu</span>
          </button>
          <ul
            id="mobile-menu-list"
            class="menu absolute bottom-full left-0 z-40 mb-2 hidden max-h-[var(--dock-room,calc(100dvh-7rem))] group-data-[edge=top]/bar:bottom-auto group-data-[edge=top]/bar:top-full group-data-[edge=top]/bar:mb-0 group-data-[edge=top]/bar:mt-2 w-64 flex-nowrap overflow-y-auto overscroll-contain rounded-box bg-base-100 p-1 text-sm shadow-lg ring-1 ring-base-content/10"
          >
            {render_slot(@menu)}
            <li class={[
              "menu-title truncate",
              @menu != [] && "mt-1 border-t border-base-300/60 pt-2"
            ]}>
              {Slipdock.Accounts.User.display_name(@current_user)}
            </li>
            <.account_menu_items current_user={@current_user} active={@active} phone />
          </ul>
        </div>
        <.mobile_tab
          navigate={~p"/work"}
          icon="hero-user"
          label="My work"
          on={@active == :work}
          count={@waiting_count}
        />

        <button
          :if={@quick_add}
          type="button"
          id="quick-add-fab"
          phx-click="toggle_quick_add"
          aria-expanded={to_string(@quick_add.open?)}
          aria-controls="quick-add-panel"
          class="flex w-14 shrink-0 flex-col items-center justify-center gap-1"
          aria-label="Quick add a card"
        >
          <span class={[
            "flex size-8 items-center justify-center rounded-full shadow-sm transition-colors",
            if(@quick_add.open?,
              do: "bg-primary text-primary-content",
              else: "bg-primary/15 text-primary"
            )
          ]}>
            <.icon name="hero-plus" class="size-5" />
          </span>
          <span class="text-[0.625rem] font-medium leading-none text-primary">Add</span>
        </button>

        <button
          :if={@alerts}
          type="button"
          phx-click="toggle_alerts"
          aria-expanded={to_string(@alerts_open)}
          aria-controls="alerts-panel"
          class={[
            "flex w-14 shrink-0 flex-col items-center justify-center gap-1",
            if(@alerts_open, do: "text-primary", else: "text-base-content/60")
          ]}
        >
          <span class="relative flex">
            <.icon name="hero-bell" class="size-5" />
            <span
              :if={@alerts != []}
              class={[
                "absolute -right-2 -top-1 min-w-4 rounded-full px-1 text-[0.625rem] font-semibold leading-4",
                alert_tint(@alerts)
              ]}
            >
              {length(@alerts)}
            </span>
          </span>
          <span class="text-[0.625rem] font-medium leading-none">Alerts</span>
        </button>

        <%!-- Templates had this slot, and a template is something you reach for
              when making a board — which is rare. A favourite is something you
              reach for all day. Templates keep their place in the avatar menu. --%>
        <.mobile_tab
          navigate={~p"/favourites"}
          icon="hero-heart"
          label="Favourites"
          on={@active == :favourites}
        />
      </div>
    </nav>
    """
  end

  @dock_in {"transition duration-200 ease-out origin-left", "opacity-0 -translate-x-4 scale-90",
            "opacity-100 translate-x-0 scale-100"}
  @dock_out {"transition duration-150 ease-in origin-left", "opacity-100 translate-x-0 scale-100",
             "opacity-0 -translate-x-4 scale-90"}

  # Open and close in the browser: JS commands survive LiveView's patches, so
  # an update to the page underneath does not fold the row back up.
  # Folding the row folds its Menu too, so it does not open again already open.
  defp toggle_mobile_dock do
    JS.toggle(to: "#mobile-dock", display: "flex", in: @dock_in, out: @dock_out)
    |> JS.toggle_attribute({"aria-expanded", "true", "false"}, to: "#mobile-fab")
    |> close_mobile_menu()
  end

  defp close_mobile_dock do
    JS.hide(to: "#mobile-dock", transition: @dock_out)
    |> JS.set_attribute({"aria-expanded", "false"}, to: "#mobile-fab")
    |> close_mobile_menu()
  end

  defp toggle_mobile_menu do
    JS.toggle(to: "#mobile-menu-list")
    |> JS.toggle_attribute({"aria-expanded", "true", "false"}, to: "#mobile-menu-button")
  end

  defp close_mobile_menu(js) do
    js
    |> JS.hide(to: "#mobile-menu-list")
    |> JS.set_attribute({"aria-expanded", "false"}, to: "#mobile-menu-button")
  end

  attr :current_user, :any, required: true
  attr :active, :atom, default: nil, doc: "the page's place in the navigation, ticked in the menu"

  attr :phone, :boolean,
    default: false,
    doc: "drawn in the phone's Menu, which also carries what a desktop header has as buttons"

  # The avatar menu's entries: the header's dropdown on a desktop, the bottom
  # row's Menu on a phone. Four sections, read top to bottom as where you go,
  # what you set up, yourself, and the server: the account's own pages are
  # one entry because the Account page has a tab for each, and the admin's
  # pages fold into one group nobody else sees. A desktop leaves out Search
  # and Ask, which are buttons beside the avatar; Favourites is one of those
  # and a tab in the phone's row too, so it is in neither menu.
  defp account_menu_items(assigns) do
    admin? = Slipdock.Accounts.admin?(assigns.current_user)

    assigns =
      assign(assigns,
        admin?: admin?,
        admin_page?: Enum.member?([:overview, :users, :tool_listings, :config], assigns.active),
        signups: if(admin?, do: waiting_signups(), else: 0),
        listings: if(admin?, do: waiting_listings(), else: 0)
      )

    ~H"""
    <.menu_link navigate={~p"/"} icon="hero-view-columns" on={@active == :boards}>Boards</.menu_link>
    <.menu_link navigate={~p"/work"} icon="hero-user" on={@active == :work}>My work</.menu_link>
    <.menu_link navigate={~p"/world"} icon="hero-globe-alt" on={@active == :world}>
      At a glance
    </.menu_link>
    <.menu_link navigate={~p"/wiki"} icon="hero-book-open" on={@active == :wiki}>Wiki</.menu_link>
    <.menu_link
      :if={@phone}
      navigate={~p"/search"}
      icon="hero-magnifying-glass-circle"
      on={@active == :search}
    >
      Search everything
    </.menu_link>
    <.menu_link :if={@phone} navigate={~p"/ask"} icon="hero-sparkles" on={@active == :ask}>
      Ask
    </.menu_link>
    <li :if={@phone}>
      <button type="button" id="quick-note-menu" phx-click={JS.push("toggle", target: "#quick-note")}>
        <.icon name="hero-pencil-square" class="size-4" /> Quick note
      </button>
    </li>

    <li class="menu-title mt-1 border-t border-base-300/60 pt-2">Set up</li>
    <.menu_link navigate={~p"/templates"} icon="hero-squares-plus" on={@active == :templates}>
      Templates
    </.menu_link>
    <.menu_link navigate={~p"/groups"} icon="hero-user-group" on={@active == :groups}>
      Groups
    </.menu_link>
    <.menu_link navigate={~p"/tools"} icon="hero-puzzle-piece" on={@active == :tools}>
      Tools
    </.menu_link>
    <.menu_link navigate={~p"/skills"} icon="hero-book-open" on={@active == :skills}>
      Skills
    </.menu_link>
    <%!-- Reachable from the menu rather than buried in the account
        tabs: somebody who has heard their board can be worked by an
        agent has no reason to look under Account for it. --%>
    <.menu_link navigate={~p"/account/agent"} icon="hero-cpu-chip" on={@active == :agent}>
      Set up an agent
    </.menu_link>

    <li class="menu-title mt-1 border-t border-base-300/60 pt-2">You</li>
    <%!-- Settings, API tokens, Import & export and the rest are the Account
          page's tabs, one click on from here. --%>
    <.menu_link navigate={~p"/account"} icon="hero-user-circle" on={@active == :account}>
      Account &amp; settings
    </.menu_link>
    <li>
      <.link href={~p"/help"}><.icon name="hero-question-mark-circle" class="size-4" /> Help</.link>
    </li>
    <li id={if @phone, do: "theme-row-menu", else: "theme-row"}>
      <div class="flex cursor-default items-center justify-between gap-2 hover:bg-transparent active:bg-transparent">
        <span class="flex items-center gap-2">
          <.icon name="hero-swatch" class="size-4" /> Theme
        </span>
        <.theme_toggle />
      </div>
    </li>

    <li :if={@admin?} class="mt-1 border-t border-base-300/60 pt-1">
      <details id={if @phone, do: "admin-menu-phone", else: "admin-menu"} open={@admin_page?}>
        <summary>
          <.icon name="hero-shield-check" class="size-4" /> Admin
          <span :if={@signups + @listings > 0} class="badge badge-sm badge-warning">
            {@signups + @listings}
          </span>
        </summary>
        <ul>
          <.menu_link navigate={~p"/overview"} icon="hero-chart-bar" on={@active == :overview}>
            Overview
          </.menu_link>
          <.menu_link navigate={~p"/users"} icon="hero-users" on={@active == :users}>
            Users <span :if={@signups > 0} class="badge badge-sm badge-warning">{@signups}</span>
          </.menu_link>
          <.menu_link
            navigate={~p"/admin/tools"}
            icon="hero-puzzle-piece"
            on={@active == :tool_listings}
          >
            Tool listings
            <span :if={@listings > 0} class="badge badge-sm badge-warning">{@listings}</span>
          </.menu_link>
          <.menu_link
            navigate={~p"/config"}
            icon="hero-wrench-screwdriver"
            on={@active == :config}
          >
            Configuration
          </.menu_link>
        </ul>
      </details>
    </li>

    <li class="mt-1 border-t border-base-300/60 pt-1">
      <.link href={~p"/logout"} method="delete"><.icon
        name="hero-arrow-right-start-on-rectangle"
        class="size-4"
      /> Sign out</.link>
    </li>
    """
  end

  attr :navigate, :string, required: true
  attr :icon, :string, required: true
  attr :on, :boolean, default: false
  slot :inner_block, required: true

  # One entry in the avatar menu, marked when it is the page you are on.
  defp menu_link(assigns) do
    ~H"""
    <li>
      <.link
        navigate={@navigate}
        aria-current={@on && "page"}
        class={@on && "bg-primary/10 font-medium text-primary"}
      >
        <.icon name={@icon} class="size-4" /> {render_slot(@inner_block)}
      </.link>
    </li>
    """
  end

  attr :navigate, :string, required: true
  attr :icon, :string, required: true
  attr :label, :string, required: true
  attr :on, :boolean, default: false
  attr :count, :integer, default: 0

  defp mobile_tab(assigns) do
    ~H"""
    <.link
      navigate={@navigate}
      aria-current={@on && "page"}
      class={[
        "flex w-14 shrink-0 flex-col items-center justify-center gap-1",
        if(@on, do: "text-primary", else: "text-base-content/60")
      ]}
    >
      <span class="relative flex">
        <.icon name={@icon} class="size-5" />
        <span
          :if={@count > 0}
          class="absolute -right-2 -top-1 min-w-4 rounded-full bg-warning px-1 text-[0.625rem] font-semibold leading-4 text-warning-content"
        >
          {@count}
        </span>
      </span>
      <span class="text-[0.625rem] font-medium leading-none">{@label}</span>
    </.link>
    """
  end

  defp alerts_tip(count, waiting) do
    alerts =
      case count do
        0 -> "No alerts"
        1 -> "1 alert"
        n -> "#{n} alerts"
      end

    label = if waiting > 0, do: "#{alerts}, #{waiting} waiting on you", else: alerts
    header_tip(label, "l")
  end

  # The badge takes the colour of the worst alert waiting.
  defp alert_tint(alerts) do
    cond do
      Enum.any?(alerts, &(&1.severity == "urgent")) -> "bg-error text-error-content"
      Enum.any?(alerts, &(&1.severity == "warning")) -> "bg-warning text-warning-content"
      true -> "bg-info text-info-content"
    end
  end

  attr :shortcuts, :map, required: true
  attr :jumps, :list, required: true

  @doc """
  The panel the `b`, `v`, `?`, `Ctrl-P` and `Ctrl-O` keys open.

  Two kinds share the one frame. The first three are *keyed*: a list of things
  each carrying its own key, which the `Keys` hook narrows as you type and
  clicks when you finish one. The last two are *filtered*: you type what you
  are after, the server says what matched, and the arrows and Enter walk the
  answer. `data-key-capture` says which kind is up, so the hook knows whether
  a letter is a key or a letter.

  Either way every row is an ordinary link or button, and works just as well
  with the mouse.
  """
  def shortcut_palette(assigns) do
    ~H"""
    <div
      id="key-palette"
      data-key-capture={if @shortcuts.panel in [:command, :find, :notes], do: "filter", else: "keys"}
      phx-click-away={JS.push("close_shortcuts")}
      phx-window-keydown={JS.push("close_shortcuts")}
      phx-key="Escape"
      class="fixed inset-0 z-[70] flex items-start justify-center overflow-y-auto bg-base-content/30 p-3 pt-[5vh] backdrop-blur-sm sm:p-4 sm:pt-[10vh]"
    >
      <div class="kanban-modal-in w-full max-w-lg overflow-hidden rounded-2xl bg-base-100 shadow-2xl ring-1 ring-base-content/10">
        <header class="flex items-center gap-2 border-b border-base-300/70 px-4 py-2.5 text-sm font-semibold">
          <.icon name={panel_icon(@shortcuts.panel)} class="size-4 text-base-content/50" />
          {panel_title(@shortcuts.panel)}
          <button
            type="button"
            class="btn btn-ghost btn-xs btn-circle ml-auto"
            phx-click={JS.push("close_shortcuts")}
            aria-label="Close"
          >
            <.icon name="hero-x-mark" class="size-4" />
          </button>
        </header>

        <ul :if={@shortcuts.panel == :boards} class="max-h-[60vh] overflow-y-auto p-1.5">
          <li :for={board <- @shortcuts.boards}>
            <.link
              navigate={SlipdockWeb.SwimlaneComponents.board_home_path(board)}
              data-shortcut={board.shortcut}
              class="flex items-center gap-2.5 rounded-lg px-2 py-1.5 text-sm hover:bg-base-200"
            >
              <.palette_key key={board.shortcut} />
              <span class={["size-2.5 shrink-0 rounded-full", Slipdock.Palette.dot(board.color)]}></span>
              <span class="min-w-0 flex-1 truncate">{board.name}</span>
              <span class="chip chip-line shrink-0 font-mono text-2xs">{board.code}</span>
            </.link>
          </li>
          <%!-- Your wiki, reached the same way (#1204). --%>
          <li :for={vault <- @shortcuts.vaults}>
            <.link
              id={"switch-vault-#{vault.id}"}
              navigate={SlipdockWeb.VaultUrls.url(vault)}
              data-shortcut={vault.shortcut}
              class="flex items-center gap-2.5 rounded-lg px-2 py-1.5 text-sm hover:bg-base-200"
            >
              <.palette_key key={vault.shortcut} />
              <.icon name="hero-archive-box" class="size-3 shrink-0 text-base-content/50" />
              <span class="min-w-0 flex-1 truncate">Wiki</span>
              <span class="chip chip-line shrink-0 text-2xs">wiki</span>
            </.link>
          </li>
          <li
            :if={@shortcuts.boards == [] and @shortcuts.vaults == []}
            class="px-3 py-6 text-center text-sm text-base-content/50"
          >
            No boards yet.
          </li>
        </ul>

        <ul :if={@shortcuts.panel == :views} class="max-h-[60vh] overflow-y-auto p-1.5">
          <li :for={jump <- @jumps}>
            <.link
              patch={!jump[:navigate] && jump.patch}
              navigate={jump[:navigate] && jump.patch}
              data-shortcut={jump.key}
              class={[
                "flex items-center gap-2.5 rounded-lg px-2 py-1.5 text-sm hover:bg-base-200",
                jump[:current] && "bg-base-200/70 font-medium"
              ]}
            >
              <.palette_key key={jump.key} />
              <.icon name={jump.icon} class="size-4 shrink-0 text-base-content/60" />
              <span class="min-w-0 flex-1 truncate">{jump.label}</span>
              <.icon :if={jump[:current]} name="hero-check" class="size-3.5 shrink-0" />
            </.link>
          </li>
        </ul>

        <div
          :if={@shortcuts.panel == :help}
          class="max-h-[70vh] space-y-4 overflow-y-auto px-4 py-3.5"
        >
          <section :for={{section, keys} <- SlipdockWeb.Shortcuts.sections()} class="space-y-1">
            <h3 class="text-2xs font-semibold uppercase tracking-wide text-base-content/45">
              {section}
            </h3>
            <dl class="space-y-0.5">
              <div :for={{key, what} <- keys} class="flex items-baseline gap-2.5 text-sm">
                <dt class="w-24 shrink-0 text-right">
                  <kbd class="rounded border border-base-content/20 bg-base-200/60 px-1.5 py-0.5 font-mono text-2xs">
                    {key}
                  </kbd>
                </dt>
                <dd class="min-w-0 flex-1 text-base-content/70">{what}</dd>
              </div>
            </dl>
          </section>
        </div>

        <div :if={Enum.member?([:command, :find, :notes], @shortcuts.panel)}>
          <form
            id="palette-form"
            phx-change="palette_filter"
            phx-submit="palette_filter"
            class="px-3 pt-3"
          >
            <input
              type="text"
              id={"palette-q-#{@shortcuts.panel}"}
              name="q"
              value={@shortcuts.query}
              phx-hook="Focus"
              data-select
              autocomplete="off"
              phx-debounce={if @shortcuts.panel in [:find, :notes], do: "100"}
              placeholder={palette_placeholder(@shortcuts.panel)}
              class="input field w-full"
            />
          </form>

          <ul id="palette-rows" phx-hook="PaletteCursor" class="max-h-[55vh] overflow-y-auto p-1.5">
            <li :for={{row, i} <- Enum.with_index(@shortcuts.results)}>
              <.palette_row
                row={row}
                panel={@shortcuts.panel}
                on={i == @shortcuts.cursor}
                group={group_of(row) != group_of(Enum.at(@shortcuts.results, i - 1)) or i == 0}
              />
            </li>
            <li
              :if={@shortcuts.results == []}
              class="px-3 py-6 text-center text-sm text-base-content/50"
            >
              {empty_palette(@shortcuts)}
            </li>
          </ul>
        </div>
      </div>
    </div>
    """
  end

  attr :row, :any, required: true
  attr :panel, :atom, required: true
  attr :on, :boolean, required: true
  attr :group, :boolean, default: false

  # One row of a filtered palette: a command to follow, or a card to open —
  # or, in the finder, the wiki page whose code was typed.
  defp palette_row(%{panel: :find, row: %Slipdock.Wiki.Page{}} = assigns) do
    ~H"""
    <.link
      navigate={~p"/boards/#{@row.board_id}/wiki/#{@row.slug}"}
      data-row
      data-on={@on && ""}
      class={[
        "flex items-center gap-2.5 rounded-lg px-2 py-1.5 text-sm hover:bg-base-200",
        @on && "bg-base-200"
      ]}
    >
      <.icon name="hero-document-text" class="size-4 shrink-0 text-base-content/50" />
      <span class="shrink-0 font-mono text-2xs text-base-content/60">{@row.code}</span>
      <span class="min-w-0 flex-1 truncate">{@row.title}</span>
      <span class="shrink-0 text-2xs text-base-content/50">{@row.board.name}</span>
    </.link>
    """
  end

  # A note in the switcher: its title, where it is, and the alias it was
  # found by when that is what matched.
  defp palette_row(%{panel: :notes} = assigns) do
    ~H"""
    <.link
      navigate={~p"/boards/#{@row.board_id}/wiki/#{@row.slug}"}
      data-row
      data-on={@on && ""}
      class={[
        "flex items-center gap-2.5 rounded-lg px-2 py-1.5 text-sm hover:bg-base-200",
        @on && "bg-base-200"
      ]}
    >
      <.icon name="hero-document-text" class="size-4 shrink-0 text-base-content/50" />
      <span class="min-w-0 flex-1">
        <span class="block truncate">
          {@row.title}
          <span :if={match?({:alias, _}, @row.matched)} class="text-base-content/50">
            · {elem(@row.matched, 1)}
          </span>
        </span>
        <span class="block truncate text-2xs text-base-content/50">{@row.path}</span>
      </span>
      <span class="shrink-0 text-2xs text-base-content/50">{@row.board}</span>
    </.link>
    """
  end

  # A card, or — found by its id or link — an archived one, which opens in
  # its board's archive where it can be restored.
  defp palette_row(%{panel: :find} = assigns) do
    ~H"""
    <.link
      navigate={
        if @row.archived_at,
          do: ~p"/boards/#{@row.board_id}/archive?#{[card: @row.id]}",
          else: ~p"/boards/#{@row.board_id}/cards/#{@row.id}"
      }
      data-row
      data-on={@on && ""}
      class={[
        "flex items-center gap-2.5 rounded-lg px-2 py-1.5 text-sm hover:bg-base-200",
        @on && "bg-base-200"
      ]}
    >
      <.icon
        name={if @row.completed, do: "hero-check-circle", else: "hero-rectangle-stack"}
        class="size-4 shrink-0 text-base-content/50"
      />
      <span class={["min-w-0 flex-1 truncate", @row.completed && "text-base-content/50 line-through"]}>
        {@row.title}
      </span>
      <span :if={@row.archived_at} class="shrink-0 text-2xs text-warning">archived</span>
      <span class="shrink-0 text-2xs text-base-content/50">{@row.board.name}</span>
    </.link>
    """
  end

  # A command that does something: a button, closing the palette on the way
  # past so the row feels like a command rather than a switch left sitting.
  defp palette_row(%{row: %{to: {:event, event, params}}} = assigns) do
    assigns = assign(assigns, :click, JS.push("close_shortcuts") |> JS.push(event, value: params))

    ~H"""
    <.palette_group :if={@group} label={@row.group} />
    <button
      type="button"
      phx-click={@click}
      data-row
      data-on={@on && ""}
      class={row_class(@row, @on)}
    >
      <.palette_command row={@row} />
    </button>
    """
  end

  # A command that goes somewhere: an ordinary link, of whichever kind.
  defp palette_row(assigns) do
    assigns = assign(assigns, :to, link_attrs(assigns.row))

    ~H"""
    <.palette_group :if={@group} label={@row.group} />
    <.link {@to} data-row data-on={@on && ""} class={row_class(@row, @on)}>
      <.palette_command row={@row} />
    </.link>
    """
  end

  defp link_attrs(%{to: {:navigate, path}}), do: %{navigate: path}
  defp link_attrs(%{to: {:patch, path}}), do: %{patch: path}
  defp link_attrs(%{to: {:href, path, method}}), do: %{href: path, method: method}

  defp row_class(row, on) do
    [
      "flex w-full items-center gap-2.5 rounded-lg px-2 py-1.5 text-left text-sm hover:bg-base-200",
      on && "bg-base-200",
      row[:current] && "font-medium"
    ]
  end

  attr :label, :string, required: true

  defp palette_group(assigns) do
    ~H"""
    <div class="px-2 pb-0.5 pt-2 text-2xs font-semibold uppercase tracking-wide text-base-content/40">
      {@label}
    </div>
    """
  end

  attr :row, :map, required: true

  defp palette_command(assigns) do
    ~H"""
    <.icon name={@row.icon} class="size-4 shrink-0 text-base-content/60" />
    <span class="min-w-0 flex-1 truncate">{@row.label}</span>
    <kbd
      :if={@row[:key]}
      class="shrink-0 rounded border border-base-content/20 bg-base-200/60 px-1.5 py-0.5 font-mono text-2xs"
    >
      {@row.key}
    </kbd>
    """
  end

  # Cards have no group; commands do, and a change of it starts a new heading.
  defp group_of(%{group: group}), do: group
  defp group_of(_), do: nil

  defp empty_palette(%{panel: :find, query: ""}),
    do: "Type to find a card on any board, its id or link, or a page's code to open it."

  defp empty_palette(%{panel: :find}), do: "No cards match."
  defp empty_palette(%{panel: :notes, query: ""}), do: "No notes yet."
  defp empty_palette(%{panel: :notes}), do: "No note's title, alias or path matches."
  defp empty_palette(_), do: "No commands match."

  attr :key, :string, default: nil

  defp palette_key(assigns) do
    ~H"""
    <kbd class={[
      "flex size-5 shrink-0 items-center justify-center rounded border font-mono text-2xs",
      if(@key,
        do: "border-base-content/20 bg-base-200/60",
        else: "border-transparent text-base-content/25"
      )
    ]}>
      {@key || "—"}
    </kbd>
    """
  end

  defp panel_title(:boards), do: "Switch board"
  defp panel_title(:views), do: "Switch view"
  defp panel_title(:help), do: "Keyboard shortcuts"
  defp panel_title(:command), do: "Commands"
  defp panel_title(:find), do: "Find a card"
  defp panel_title(:notes), do: "Open a note"

  defp panel_icon(:boards), do: "hero-view-columns"
  defp panel_icon(:views), do: "hero-rectangle-group"
  defp panel_icon(:help), do: "hero-command-line"
  defp panel_icon(:command), do: "hero-chevron-right"
  defp panel_icon(:find), do: "hero-magnifying-glass"
  defp panel_icon(:notes), do: "hero-document-magnifying-glass"

  defp palette_placeholder(:find), do: "Type a card's title, or a page's code (W-31)…"
  defp palette_placeholder(:notes), do: "Type part of a note's title, alias or path…"
  defp palette_placeholder(_), do: "Type a command, a board, a page…"

  attr :links, :list, default: []

  @doc """
  The boards and vaults the person pinned to the header (#1205), as the icons
  they chose, just left of quick add. Set up in Account settings (see
  `Slipdock.HeaderLinks`). A phone's header has no room for them; its
  Favourites tab is the same idea.
  """
  def header_links(assigns) do
    ~H"""
    <nav
      :if={@links != []}
      id="header-links"
      aria-label="Pinned"
      class="hidden items-center gap-1 sm:flex"
    >
      <.link
        :for={link <- @links}
        id={"header-link-#{link.id}"}
        navigate={header_link_path(link)}
        title={link.name}
        aria-label={link.name}
        class="btn btn-ghost btn-sm btn-square"
      >
        <.icon name={Slipdock.Wiki.Icons.class(link.icon) || "hero-link"} class="size-5" />
      </.link>
    </nav>
    """
  end

  @doc "Where a header link goes: the board's home view, or the vault's top."
  def header_link_path(%{target: %Slipdock.Vaults.Vault{} = vault}),
    do: SlipdockWeb.VaultUrls.url(vault)

  def header_link_path(%{target: board}),
    do: SlipdockWeb.SwimlaneComponents.board_home_path(board)

  attr :quick_add, :map, required: true

  @doc """
  The quick add section of the header bar: a box to tap, opening a one-line
  form that puts a card on the default board and list (both set in Account
  settings). The line itself is read by `Slipdock.QuickAdd.Capture`, which
  lifts out the dates, priority, flags, tags, assignee, and the board or
  list when the line names one.

  Both the form and its input are named by `form_key`, which the hook bumps
  after each card is added: a new id makes the browser build a fresh, empty
  input rather than keep the focused one (LiveView never patches the value
  of the field you are typing in), and `phx-mounted` puts the cursor back —
  cleared and ready for the next line.
  """
  def quick_add_bar(assigns) do
    ~H"""
    <div class="relative contents sm:block" id="quick-add">
      <button
        type="button"
        id="quick-add-open"
        phx-click="toggle_quick_add"
        aria-expanded={to_string(@quick_add.open?)}
        aria-controls="quick-add-panel"
        title={header_tip("Quick add a card", "q")}
        aria-label={header_tip("Quick add a card", "q")}
        class={[
          "btn btn-ghost btn-sm btn-square hidden sm:inline-flex",
          @quick_add.open? && "bg-base-200 text-primary"
        ]}
      >
        <.icon name="hero-plus-circle" class="size-5" />
      </button>
      <div
        :if={@quick_add.open?}
        id="quick-add-panel"
        phx-click-away={JS.push("toggle_quick_add")}
        phx-window-keydown={JS.push("toggle_quick_add")}
        phx-key="Escape"
        class={[
          "kanban-modal-in z-50 overflow-hidden rounded-box bg-base-100 shadow-xl ring-1 ring-base-content/10",
          "fixed inset-x-2 top-[3.25rem]",
          "sm:absolute sm:inset-x-auto sm:right-0 sm:top-full sm:mt-1.5 sm:w-[min(30rem,calc(100vw-1rem))]"
        ]}
      >
        <form
          id={"quick-add-form-#{@quick_add.form_key}"}
          phx-submit="quick_add_submit"
          class="flex items-center gap-2 border-b border-base-300/70 px-3 py-2.5"
        >
          <.icon
            :if={!@quick_add.busy?}
            name={if @quick_add.ai?, do: "hero-sparkles", else: "hero-plus"}
            class="size-4 shrink-0 text-base-content/40"
          />
          <.icon
            :if={@quick_add.busy?}
            name="hero-arrow-path"
            class="size-4 shrink-0 text-primary motion-safe:animate-spin"
          />
          <input
            type="text"
            name="text"
            id={"quick-add-input-#{@quick_add.form_key}"}
            value={@quick_add.text}
            phx-mounted={JS.focus()}
            readonly={@quick_add.busy?}
            placeholder={quick_add_placeholder(@quick_add)}
            class="input field-bare min-w-0 flex-1 px-1"
            autocomplete="off"
          />
          <button type="submit" class="btn btn-primary btn-xs" disabled={@quick_add.busy?}>
            Add
          </button>
        </form>

        <p :if={@quick_add.destination} class="px-3 py-2 text-2xs text-base-content/50">
          Goes to
          <span class="font-medium text-base-content/70">{elem(@quick_add.destination, 0)}</span>
          › <span class="font-medium text-base-content/70">{elem(@quick_add.destination, 1)}</span>
          unless the line says otherwise.
          <.link navigate={~p"/account/settings"} class="link link-hover text-primary">Change</.link>
        </p>
        <p :if={is_nil(@quick_add.destination)} class="px-3 py-2 text-2xs text-warning">
          You have no board to add to yet — make one first.
        </p>

        <%!-- Quick note lives here from lg up (#1713), where the header has
              no button of its own for it: the other quick way to put
              something down. --%>
        <div class="flex items-center border-t border-base-300/70 px-1.5 py-1">
          <button
            type="button"
            id="quick-add-note"
            phx-click={JS.push("toggle_quick_add") |> JS.push("toggle", target: "#quick-note")}
            class="btn btn-ghost btn-xs gap-1.5 font-normal"
          >
            <.icon name="hero-pencil-square" class="size-3.5" /> Quick note instead
            <kbd class="rounded border border-base-content/20 px-1 font-mono text-2xs text-base-content/60">
              ⇧⌥N
            </kbd>
          </button>
        </div>

        <div :if={@quick_add.error} class="border-t border-base-300/70 px-3 py-2 text-xs text-error">
          {@quick_add.error}
        </div>

        <div :if={@quick_add.result} class="border-t border-base-300/70 bg-base-200/40 px-3 py-2.5">
          <div class="flex items-start gap-2">
            <.icon name="hero-check-circle" class="mt-0.5 size-4 shrink-0 text-success" />
            <div class="min-w-0 flex-1">
              <.link
                navigate={
                  ~p"/boards/#{@quick_add.result.board.id}/cards/#{@quick_add.result.card.id}"
                }
                class="block truncate text-sm font-medium hover:underline"
              >
                {@quick_add.result.card.title}
              </.link>
              <p class="mt-0.5 text-2xs text-base-content/50">
                added to {@quick_add.result.board.name} › {@quick_add.result.column.name}
              </p>
              <.quick_chips
                :if={@quick_add.result.chips != []}
                chips={@quick_add.result.chips}
                class="mt-1.5"
              />
              <p
                :for={note <- @quick_add.result.notes}
                class="mt-1 text-2xs italic text-base-content/50"
              >
                {note}
              </p>
            </div>
            <button
              type="button"
              class="btn btn-ghost btn-xs btn-square opacity-40 hover:opacity-100"
              phx-click="quick_add_dismiss"
              aria-label="Dismiss"
            >
              <.icon name="hero-x-mark" class="size-3.5" />
            </button>
          </div>
        </div>
      </div>
    </div>
    """
  end

  defp quick_add_placeholder(%{ai?: true}), do: "Call the printers about banners, friday, urgent"
  defp quick_add_placeholder(_), do: "Write the launch post due: friday #high"

  attr :alerts, :list, required: true
  attr :open, :boolean, default: false

  attr :waiting_count, :integer,
    default: 0,
    doc: "what waits on the person: folded into the badge from lg up, and the panel's first row"

  @doc """
  The alerts section of the header bar: always there, collapsed to a count,
  expanding into the list of alerts automation rules have raised. Each one
  is dismissed by the person reading it; other people keep theirs.

  From lg up the header has no separate "waiting on you" button (#1713), so
  the badge counts what waits on you as well, and the panel opens with a row
  that goes to My work.
  """
  def alerts_bar(assigns) do
    count = length(assigns.alerts)

    assigns =
      assign(assigns,
        count: count,
        tip: alerts_tip(count, assigns.waiting_count),
        worst:
          Enum.find_value(
            ~w(urgent warning),
            &if(Enum.any?(assigns.alerts, fn a -> a.severity == &1 end), do: &1)
          )
      )

    ~H"""
    <%!-- A flex box at sm and up, centring the bell on the row's middle
          line: as a block, the button sat on a text baseline and dropped a
          few pixels below the icons beside it (#1675). On a phone it is
          display: contents, so the button lives in the bottom bar. --%>
    <div class="relative contents sm:flex sm:items-center" id="alerts-bar">
      <button
        type="button"
        phx-click="toggle_alerts"
        aria-expanded={to_string(@open)}
        aria-controls="alerts-panel"
        class={[
          "btn btn-ghost btn-sm relative hidden transition-colors sm:inline-flex",
          cond do
            @count > 0 -> "gap-1 px-2"
            @waiting_count > 0 -> "btn-square lg:w-auto lg:gap-1 lg:px-2"
            true -> "btn-square"
          end,
          @open && "bg-base-200",
          @worst == "urgent" && "text-error",
          @worst == "warning" && "text-warning"
        ]}
        title={@tip}
        aria-label={@tip}
      >
        <.icon name="hero-bell" class="size-4" />
        <%!-- The count shows only when there is something to read: a nought
              was one more mark in a row of icons, saying nothing. It sits
              beside the bell, as the waiting count sits beside the hand,
              not up on its shoulder: perched there it stood above the row,
              and the bell under it looked to hang below the icons beside
              it (#1675). --%>
        <span
          :if={@count > 0}
          id="alerts-count"
          class={[
            "min-w-5 rounded-full px-1.5 text-xs font-semibold leading-5 tabular-nums",
            @worst == "urgent" && "bg-error text-error-content motion-safe:animate-pulse",
            @worst == "warning" && "bg-warning text-warning-content",
            is_nil(@worst) && "bg-info text-info-content",
            @waiting_count > 0 && "lg:hidden"
          ]}
        >
          {@count}
        </span>
        <span
          :if={@waiting_count > 0}
          id="alerts-total"
          class={[
            "hidden min-w-5 rounded-full px-1.5 text-xs font-semibold leading-5 tabular-nums lg:inline-block",
            if(@worst == "urgent",
              do: "bg-error text-error-content",
              else: "bg-warning text-warning-content"
            )
          ]}
        >
          {@count + @waiting_count}
        </span>
      </button>

      <div
        :if={@open}
        id="alerts-panel"
        phx-click-away={JS.push("toggle_alerts")}
        phx-window-keydown={JS.push("toggle_alerts")}
        phx-key="Escape"
        class={[
          "kanban-modal-in z-50 overflow-hidden rounded-box bg-base-100 shadow-xl ring-1 ring-base-content/10",
          "fixed inset-x-2 bottom-[calc(4.5rem+env(safe-area-inset-bottom)+0.5rem)]",
          "sm:absolute sm:inset-x-auto sm:bottom-auto sm:right-0 sm:top-full sm:mt-1.5 sm:w-[min(24rem,calc(100vw-1rem))]"
        ]}
      >
        <div class="flex items-center justify-between border-b border-base-300/70 px-3 py-2">
          <span class="text-sm font-semibold">Alerts</span>
          <button
            :if={@alerts != []}
            type="button"
            class="btn btn-ghost btn-xs"
            phx-click="dismiss_all_alerts"
          >
            Dismiss all
          </button>
        </div>
        <.link
          :if={@waiting_count > 0}
          id="alerts-waiting"
          navigate={~p"/work"}
          class="flex items-center gap-2.5 border-b border-base-300/70 px-3 py-2.5 text-sm hover:bg-base-200/50"
        >
          <.icon name="hero-hand-raised" class="size-4 shrink-0 text-warning" />
          <span class="min-w-0 flex-1 font-medium">{@waiting_count} waiting on you</span>
          <span class="text-2xs text-primary">My work →</span>
        </.link>
        <p
          :if={@alerts == [] && @waiting_count == 0}
          class="px-3 py-6 text-center text-sm text-base-content/50"
        >
          Nothing needs your attention.
        </p>
        <ul class="max-h-[60vh] divide-y divide-base-300/60 overflow-y-auto kanban-scroll">
          <li
            :for={alert <- @alerts}
            id={"alert-#{alert.id}"}
            class="group flex items-start gap-2.5 px-3 py-2.5 hover:bg-base-200/50"
          >
            <.icon
              name={Slipdock.Automations.Alert.icon(alert.severity)}
              class={[
                "mt-0.5 size-4 shrink-0",
                alert.severity == "urgent" && "text-error",
                alert.severity == "warning" && "text-warning",
                alert.severity == "info" && "text-info"
              ]}
            />
            <div class="min-w-0 flex-1">
              <p class="text-sm font-medium leading-snug">{alert.title}</p>
              <p :if={alert.body} class="mt-0.5 whitespace-pre-line text-xs text-base-content/70">
                {alert.body}
              </p>
              <div class="mt-1 flex items-center gap-2 text-2xs text-base-content/50">
                <.link
                  :if={alert.card}
                  navigate={~p"/boards/#{alert.board_id}/cards/#{alert.card_id}"}
                  class="truncate font-medium text-primary hover:underline"
                >
                  {alert.card.title}
                </.link>
                <span :if={alert.board} class="truncate">{alert.board.name}</span>
              </div>
            </div>
            <button
              type="button"
              class="btn btn-ghost btn-xs btn-square opacity-40 transition-opacity group-hover:opacity-100"
              phx-click="dismiss_alert"
              phx-value-id={alert.id}
              aria-label={"Dismiss “#{alert.title}”"}
              title="Dismiss"
            >
              <.icon name="hero-x-mark" class="size-3.5" />
            </button>
          </li>
        </ul>
      </div>
    </div>
    """
  end

  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <%!-- The tab is older than the server (`SlipdockWeb.StaleAssetsHook`).
            It is running the old stylesheet, so only classes that stylesheet
            already had, and an inline style for the one it lacked. --%>
      <div
        :if={msg = Phoenix.Flash.get(@flash, :stale_assets)}
        id="stale-assets"
        role="status"
        class="pointer-events-none fixed inset-x-0 top-3 z-50 flex justify-center px-4"
      >
        <div
          class="kanban-toast-in flex w-fit max-w-full items-center gap-3 rounded-box bg-base-100 p-3.5 text-sm text-base-content shadow-xl ring-1 ring-base-content/10"
          style="pointer-events: auto"
        >
          <.icon name="hero-arrow-path" class="size-5 shrink-0 text-primary" />
          <p class="min-w-0 flex-1">{msg}</p>
          <%!-- A plain link to this same address: a full page load, which
                fetches the new assets. --%>
          <a href="" id="stale-assets-reload" class="btn btn-primary btn-sm">
            {gettext("Reload")}
          </a>
          <button
            type="button"
            class="group -m-1 shrink-0 cursor-pointer rounded-md p-1 hover:bg-base-200"
            aria-label={gettext("close")}
            phx-click={
              JS.push("lv:clear-flash", value: %{key: :stale_assets}) |> hide("#stale-assets")
            }
          >
            <.icon name="hero-x-mark" class="size-4 opacity-50 group-hover:opacity-100" />
          </button>
        </div>
      </div>

      <.flash kind={:info} flash={@flash} auto_dismiss />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title={gettext("We can't find the internet")}
        phx-disconnected={show(".phx-client-error #client-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title={gettext("Something went wrong!")}
        phx-disconnected={show(".phx-server-error #server-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end

  attr :class, :string, default: "size-7"
  attr :variant, :atom, default: :simple, values: [:simple, :detailed]

  @doc """
  The app mark. The icon ships with its own tile and corner radius (see
  `brand/BRAND.md`), so there is no wrapper tile here to tint — the brand is
  fixed rather than themed.

  BRAND.md asks for the simplified icon below 48px and the detailed one at 48px
  and above, which is why the variant is a choice rather than one file
  everywhere: the detailed one silts up at header size and the simple one looks
  bare when it is big.
  """
  def brand_mark(assigns) do
    ~H"""
    <span class={["inline-flex shrink-0", @class]}>
      <img src={brand_icon(@variant, :light)} alt="Slipdock" class="size-full dark:hidden" />
      <img src={brand_icon(@variant, :dark)} alt="Slipdock" class="hidden size-full dark:block" />
    </span>
    """
  end

  # BRAND.md: never the navy tile on a dark surface. Against this theme's dark
  # header the ink tile measures 1.3:1 — a shape nobody can see — so dark takes
  # the reversed artwork, light tile and ink piers.
  defp brand_icon(:detailed, :dark), do: ~p"/images/brand/icon-reversed.svg"
  defp brand_icon(:detailed, _), do: ~p"/images/brand/icon.svg"
  defp brand_icon(_, :dark), do: ~p"/images/brand/icon-simple-reversed.svg"
  defp brand_icon(_, _), do: ~p"/images/brand/icon-simple.svg"

  attr :class, :string, default: "h-4"

  @doc """
  The name, as artwork rather than as text.

  The dot of the "i" is the orange card, tilted — BRAND.md is explicit that the
  wordmark is never drawn with an ordinary dot, which is exactly what setting
  "Slipdock" in the UI font produces. The two variants differ only in the
  letter colour (Harbor ink on light, Page on dark); the card stays orange in
  both, so they are swapped by theme rather than recoloured.

  The file carries its own `<title>`, so the `alt` here is what a screen reader
  announces and the name stays readable to one.
  """
  def brand_wordmark(assigns) do
    ~H"""
    <span class={["inline-flex items-center", @class]}>
      <img
        src={~p"/images/brand/wordmark.svg"}
        alt="Slipdock"
        class="h-full w-auto dark:hidden"
      />
      <img
        src={~p"/images/brand/wordmark-reversed.svg"}
        alt="Slipdock"
        class="hidden h-full w-auto dark:block"
      />
    </span>
    """
  end

  @doc """
  Provides dark vs light theme toggle based on themes defined in app.css.
  """
  def theme_toggle(assigns) do
    ~H"""
    <div class="card relative flex flex-row items-center rounded-full border-2 border-base-300 bg-base-300">
      <div class="absolute left-0 h-full w-1/3 rounded-full border-1 border-base-200 bg-base-100 brightness-200 transition-[left] [[data-theme-source=system]_&]:left-0 [[data-theme=light]_&]:left-1/3 [[data-theme=dark]_&]:left-2/3" />

      <button
        class="flex w-1/3 cursor-pointer p-1.5"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="system"
        title="System theme"
      >
        <.icon name="hero-computer-desktop-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex w-1/3 cursor-pointer p-1.5"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="light"
        title="Light theme"
      >
        <.icon name="hero-sun-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex w-1/3 cursor-pointer p-1.5"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="dark"
        title="Dark theme"
      >
        <.icon name="hero-moon-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>
    </div>
    """
  end

  @doc """
  Tells `assets/js/posthog.js` the PostHog project key and where to send
  events, when an admin has configured one on the Configuration page. Renders
  nothing otherwise, and without the tag the script loads nothing.
  """
  def posthog_meta(assigns) do
    assigns = assign(assigns, :posthog, Slipdock.Settings.posthog())

    ~H"""
    <meta
      :if={@posthog}
      name="posthog"
      content={@posthog.key}
      data-host={@posthog.host}
      data-assets={@posthog.assets}
      data-respect-dnt={to_string(@posthog.respect_dnt)}
    />
    """
  end

  @doc """
  The one confirmation box every page shares, in place of the browser's own.

  Anything that asks first carries `data-confirm="Delete this card?"`, and
  `assets/js/confirm.js` opens this `<dialog>` instead of `window.confirm`:
  the same question, but in the app's own type and colours, with a button
  that says what it is about to do rather than *OK*, and red when that is
  something that cannot be taken back. Escape, the backdrop and *Cancel* all
  say no. It lives in the root layout, outside every LiveView, so a patch
  never redraws it half-open — and a page without it falls back to the
  browser's box rather than going ahead unasked.
  """
  def confirm_dialog(assigns) do
    ~H"""
    <dialog
      id="confirm-dialog"
      class="modal modal-bottom sm:modal-middle"
      aria-labelledby="confirm-dialog-message"
    >
      <form method="dialog" class="modal-box max-w-sm">
        <p id="confirm-dialog-message" class="text-sm leading-relaxed whitespace-pre-line"></p>
        <div class="modal-action mt-5">
          <button type="submit" value="cancel" class="btn btn-ghost btn-sm" data-confirm-cancel>
            Cancel
          </button>
          <button type="submit" value="confirm" class="btn btn-primary btn-sm" data-confirm-ok>
            OK
          </button>
        </div>
      </form>
      <form method="dialog" class="modal-backdrop">
        <button type="submit" value="cancel" aria-label="Cancel">Cancel</button>
      </form>
    </dialog>
    """
  end

  @doc """
  The passphrase box for Meld Encrypt's encrypted notes (W-103 R6), shared
  by every page like the confirmation box above. `assets/js/meld_view.js`
  opens it to decrypt (one passphrase), to encrypt (twice, and a hint), and
  `assets/js/meld_editor.js` to type a new secret or edit a decrypted one.
  It is a `method="dialog"` form outside every LiveView, so nothing typed
  into it is ever submitted or pushed to the server.
  """
  def meld_dialog(assigns) do
    ~H"""
    <dialog
      id="meld-dialog"
      class="modal modal-bottom sm:modal-middle"
      aria-labelledby="meld-dialog-title"
    >
      <form method="dialog" class="modal-box max-w-lg" autocomplete="off" data-meld-form>
        <h3 id="meld-dialog-title" class="text-base font-semibold">Decrypt</h3>
        <p data-meld-hint class="mt-1 text-sm text-base-content/60" hidden></p>
        <label data-meld-text-row class="mt-4 block text-sm" hidden>
          <span data-meld-text-label>Text to encrypt</span>
          <textarea
            data-meld-text
            rows="8"
            class="textarea field mt-1 w-full field-mono"
            autocomplete="off"
            spellcheck="false"
          ></textarea>
        </label>
        <div data-meld-pass-rows>
          <label class="mt-4 block text-sm">
            Passphrase
            <input
              type="password"
              data-meld-passphrase
              class="input field mt-1 w-full"
              autocomplete="off"
            />
          </label>
          <label data-meld-confirm-row class="mt-3 block text-sm" hidden>
            Passphrase again
            <input
              type="password"
              data-meld-confirm
              class="input field mt-1 w-full"
              autocomplete="off"
            />
          </label>
          <label data-meld-hint-row class="mt-3 block text-sm" hidden>
            Hint <span class="text-base-content/50">(optional, kept unencrypted)</span>
            <input
              type="text"
              data-meld-new-hint
              class="input field mt-1 w-full"
              autocomplete="off"
            />
          </label>
          <label class="mt-3 flex items-center gap-2 text-sm">
            <input type="checkbox" data-meld-remember class="checkbox" /> Remember for this session
          </label>
        </div>
        <p data-meld-error class="mt-3 text-sm text-error" hidden></p>
        <div class="modal-action mt-5">
          <button
            type="submit"
            value="remove"
            class="btn btn-ghost btn-error btn-sm mr-auto"
            data-meld-remove
            hidden
          >
            Remove encryption
          </button>
          <button type="submit" value="cancel" class="btn btn-ghost btn-sm">Cancel</button>
          <button type="submit" value="ok" class="btn btn-primary btn-sm" data-meld-ok>
            Decrypt
          </button>
        </div>
      </form>
      <form method="dialog" class="modal-backdrop">
        <button type="submit" value="cancel" aria-label="Cancel">Cancel</button>
      </form>
    </dialog>
    """
  end

  # How many people are waiting for an admin to say yes. Only ever asked on an
  # admin's own menu, so the query costs nothing on anybody else's page — and a
  # queue with no badge is a queue discovered a month late.
  defp waiting_signups do
    if Slipdock.Settings.signup_mode() == :approval,
      do: Slipdock.Accounts.count_pending_signups(),
      else: 0
  end

  defp waiting_listings, do: length(Slipdock.Tools.listing_queue())
end

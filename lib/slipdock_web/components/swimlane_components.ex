defmodule SlipdockWeb.SwimlaneComponents do
  @moduledoc """
  The swimlane view: a configuration toolbar (axes, date grouping, sorting,
  filters, display options, saved views) and the grid itself.
  """
  use SlipdockWeb, :html

  import SlipdockWeb.SlipdockComponents
  import SlipdockWeb.ShareComponents
  alias Slipdock.Fields.People
  alias Slipdock.Palette
  alias Slipdock.Swimlanes.Config

  @section_title "text-2xs font-semibold uppercase tracking-wide text-base-content/60"

  ## Toolbar ---------------------------------------------------------------

  @doc """
  The parts of a board view's toolbar, in the one order every view keeps
  (#1711): what `view_toolbar/1` marks each with as `data-tb`.
  """
  def toolbar_order,
    do: ~w(switcher search filter nav view-options display description count select views actions)

  attr :id, :string, default: "view-toolbar"
  attr :mode, :atom, required: true, doc: "the view the toolbar is for"
  attr :shown, :integer, required: true, doc: "how many cards the view shows"
  attr :hidden, :integer, default: 0, doc: "how many the filters hide"

  attr :form, :string,
    default: nil,
    doc: "a `swim_config` form's id to hold search to Display; nil when each part posts its own"

  attr :board, :any,
    default: nil,
    doc: "the board, for its Description button (#4177): shown when it has one"

  slot :switcher, doc: "the view switcher, first"
  slot :shared, doc: "for a view-only reader, the shared view's name in place of the switcher"
  slot :search
  slot :filter
  slot :nav, doc: "a dated view's previous/today/next: the view's own, but never folded"
  slot :own, doc: "the view's own controls, which fold into View options when they don't fit"
  slot :display
  slot :select, doc: "the board's Select, right of the count"
  slot :views, doc: "the loaded view and the Views menu"
  slot :actions, doc: "the board's own buttons, last"

  @doc """
  The toolbar every board view wears (#1711): the board's own and
  `swim_toolbar/1` alike. One order, left to right: view switcher, search,
  Filter, the view's own controls, Display, the board's Description (when it
  has one, #4177; folded, it is its icon and the count makes way for it);
  then on the right the count,
  Select, Views and the board's buttons. Each part is marked `data-tb`
  (`toolbar_order/0`), so tests can read the order back.

  It stays one row. From `sm` up, when the view's own controls would wrap
  the row, the `ToolbarFold` hook (`assets/js/toolbar_fold.js`) folds them
  into a **View options** popover: they stay where they are in the form, so
  they still post, and are only drawn differently. On a phone they are the
  Options drawer instead (`.tools`, with Display).
  """
  def view_toolbar(assigns) do
    ~H"""
    <div
      id={@id}
      data-mode={@mode}
      phx-hook="ToolbarFold"
      class={
        [
          "view-toolbar relative flex flex-wrap items-center gap-x-2 gap-y-2 border-b border-base-300 bg-base-100/70 px-3 py-2 text-sm max-sm:gap-x-1",
          # On a phone (#1717) a toolbar with nothing to put in an Options
          # drawer never wraps; one with a drawer wraps only to open it.
          @own == [] && "max-sm:flex-nowrap"
        ]
      }
    >
      <div :if={@switcher != []} data-tb="switcher" class="contents">{render_slot(@switcher)}</div>
      <span :if={@switcher != []} class="hidden h-5 w-px bg-base-300 sm:block"></span>
      {render_slot(@shared)}
      <.maybe_form id={@form}>
        <div :if={@search != []} data-tb="search" class="contents">{render_slot(@search)}</div>
        <div :if={@filter != []} data-tb="filter" class="contents">{render_slot(@filter)}</div>
        <div :if={@nav != []} data-tb="nav" class="contents">{render_slot(@nav)}</div>
        <div :if={@own != []} id="swim-tools" class="tools">
          <div data-tb="view-options" class="view-options">
            <button
              id="view-options-toggle"
              type="button"
              class="view-options-toggle btn btn-ghost btn-sm gap-1"
              aria-haspopup="true"
              aria-expanded="false"
              aria-controls="view-options"
            >
              <.icon name="hero-adjustments-vertical" class="size-4" /> View options
              <.icon name="hero-chevron-down" class="size-3" />
            </button>
            <div id="view-options" class="view-own" data-role="view-options-panel">
              {render_slot(@own)}
            </div>
          </div>
          <div :if={@display != []} data-tb="display" class="contents">{render_slot(@display)}</div>
        </div>
        <div :if={@own == [] and @display != []} data-tb="display" class="contents">
          {render_slot(@display)}
        </div>
      </.maybe_form>
      <.board_description board={@board} />
      <.tools_toggle :if={@own != []} target="#swim-tools" />

      <div class="ml-auto flex shrink-0 items-center gap-2 max-sm:gap-1">
        <span
          data-tb="count"
          class="hidden whitespace-nowrap text-xs text-base-content/50 lg:inline"
          title="Cards shown"
        >
          {@shown} {if @shown == 1, do: "card", else: "cards"}<span :if={@hidden > 0}> · {@hidden} hidden</span>
        </span>
        <div :if={@select != []} data-tb="select" class="contents">{render_slot(@select)}</div>
        <div :if={@views != []} data-tb="views" class="contents">{render_slot(@views)}</div>
        <div :if={@actions != []} data-tb="actions" class="contents">{render_slot(@actions)}</div>
      </div>
    </div>
    """
  end

  attr :board, :any, required: true

  # The board's Description button (#4177), right of Display: the whole
  # description, read as Markdown, in a popover. Everywhere else shows only
  # its first line (`Slipdock.Boards.Board.summary/1`). Nothing at all on a
  # board without one. The popover is as wide as the screen less a margin
  # (#4256): `DropdownAlign` holds it inside the screen, so it sits flush
  # with the left margin whatever the button's place in the toolbar.
  defp board_description(assigns) do
    board = assigns.board
    text = if board && Slipdock.Boards.Board.summary(board), do: board.description
    assigns = assign(assigns, :text, text)

    ~H"""
    <div
      :if={@text}
      id="board-description-menu"
      data-tb="description"
      class="dropdown"
      phx-hook="DropdownAlign"
    >
      <div
        id="board-description-toggle"
        tabindex="0"
        role="button"
        class="btn btn-ghost btn-sm gap-1"
        title="What this board is about"
        aria-label="Description"
      >
        <.icon name="hero-information-circle" class="size-4" />
        <span class="board-description-label hidden sm:inline">Description</span>
      </div>
      <div
        id="board-description"
        tabindex="0"
        class="dropdown-content z-40 mt-2 max-h-[80vh] w-[calc(100vw-2rem)] overflow-y-auto rounded-2xl bg-base-100 p-4 shadow-xl ring-1 ring-base-content/10 sm:p-6"
      >
        <div class="card-prose break-words text-sm" phx-no-format>{SlipdockWeb.RichText.markdown(@text)}</div>
      </div>
    </div>
    """
  end

  attr :id, :string, default: nil
  slot :inner_block, required: true

  # The `swim_config` form around a toolbar's middle when it posts as one, or
  # nothing at all when its parts post their own (the board's).
  defp maybe_form(%{id: nil} = assigns), do: ~H"{render_slot(@inner_block)}"

  defp maybe_form(assigns) do
    ~H"""
    <form id={@id} phx-change="swim_config" phx-submit="swim_config" class="contents">
      {render_slot(@inner_block)}
    </form>
    """
  end

  attr :fields, :list, required: true
  attr :kept, :map, required: true, doc: "the config's `field_filters`"
  attr :section_title, :string, required: true

  # A view's custom-field filters (#3608), as inputs of the `swim_config`
  # form (`field_filters[<id>][…]`), so they are kept in the address and a
  # saved view like the rest of its filters. `_field_filters` tells the form
  # they were on it, so none set clears them (`Config.from_form/2`).
  defp view_field_filters(assigns) do
    ~H"""
    <div data-role="view-filter-fields">
      <input type="hidden" name="_field_filters" value="1" />
      <p class={["mb-1.5", @section_title]}>Fields</p>
      <div class="space-y-2">
        <div
          :for={field <- @fields}
          :if={
            Slipdock.Boards.FieldDefinition.text_kind?(field.kind) or
              field.kind in ~w(select rating number formula date checkbox person)
          }
          data-field-filter={field.key}
        >
          <% kept = Map.get(@kept, to_string(field.id), %{}) %>
          <% name = "field_filters[#{field.id}]" %>
          <p class="mb-1 text-xs text-base-content/70">{field.name}</p>
          <div :if={field.kind == "select"} class="flex flex-wrap gap-1">
            <label :for={option <- field.options} class="cursor-pointer">
              <input
                type="checkbox"
                name={"#{name}[options][]"}
                value={option["key"]}
                checked={option["key"] in List.wrap(kept["options"])}
                class="peer sr-only"
              />
              <span class="btn btn-xs btn-ghost peer-checked:btn-primary">{option["label"]}</span>
            </label>
          </div>
          <%!-- A person field (#3614): Me, whoever opens the view, and each member. --%>
          <div :if={field.kind == "person"} class="flex flex-wrap gap-1">
            <label :for={{value, label} <- People.filter_choices(field)} class="cursor-pointer">
              <input
                type="checkbox"
                name={"#{name}[people][]"}
                value={value}
                checked={value in List.wrap(kept["people"])}
                class="peer sr-only"
              />
              <span class="btn btn-xs btn-ghost peer-checked:btn-primary">{label}</span>
            </label>
          </div>
          <select
            :if={field.kind == "rating"}
            name={"#{name}[min]"}
            class="select field w-full"
            aria-label={"#{field.name} at least"}
          >
            <option value="">Any</option>
            <option
              :for={n <- 1..Slipdock.Boards.FieldDefinition.rating_max(field)//1}
              value={n}
              selected={kept["min"] == n}
            >
              {n}★ or more
            </option>
          </select>
          <div :if={field.kind in ~w(number formula)} class="flex items-center gap-1">
            <input
              type="number"
              step="any"
              name={"#{name}[min]"}
              value={kept["min"]}
              placeholder="min"
              aria-label={"#{field.name} from"}
              phx-debounce="400"
              class="input field w-full"
            />
            <input
              type="number"
              step="any"
              name={"#{name}[max]"}
              value={kept["max"]}
              placeholder="max"
              aria-label={"#{field.name} to"}
              phx-debounce="400"
              class="input field w-full"
            />
          </div>
          <div :if={field.kind == "date"} class="flex items-center gap-1">
            <.date_field
              id={"view-filter-#{field.id}-from"}
              name={"#{name}[from]"}
              value={kept["from"]}
              placeholder="From"
              aria-label={"#{field.name} from"}
            />
            <.date_field
              id={"view-filter-#{field.id}-to"}
              name={"#{name}[to]"}
              value={kept["to"]}
              placeholder="To"
              aria-label={"#{field.name} to"}
            />
          </div>
          <div :if={field.kind == "checkbox"} class="flex flex-wrap gap-1">
            <label
              :for={{value, label} <- [{"", "Any"}, {"true", "On"}, {"false", "Off"}]}
              class="cursor-pointer"
            >
              <input
                type="radio"
                name={"#{name}[checked]"}
                value={value}
                checked={to_string(kept["checked"]) == value}
                class="peer sr-only"
              />
              <span class="btn btn-xs btn-ghost peer-checked:btn-primary">{label}</span>
            </label>
          </div>
          <input
            :if={Slipdock.Boards.FieldDefinition.text_kind?(field.kind)}
            type="text"
            name={"#{name}[text]"}
            value={kept["text"]}
            placeholder="contains…"
            aria-label={"#{field.name} contains"}
            phx-debounce="400"
            class="input field w-full"
          />
        </div>
      </div>
    </div>
    """
  end

  attr :board, :any, required: true
  attr :config, Config, required: true
  attr :view, :any, default: nil, doc: "the saved view currently loaded, if any"
  attr :card_view_names, :list, default: [], doc: "the reader's named card views (#2031)"
  attr :dirty, :boolean, default: false, doc: "config differs from the loaded saved view"
  attr :grid, :map, required: true
  attr :form_key, :integer, required: true
  attr :mode, :atom, default: :swimlanes, doc: ":swimlanes, :table, :timeline or :calendar"
  attr :nav, :map, default: nil, doc: "timeline/calendar: %{title, prev, next}"
  attr :can_write, :boolean, default: true
  attr :can_manage, :boolean, default: false, doc: "board owner: may share views"
  attr :view_only, :boolean, default: false, doc: "access only through granted views"
  attr :allowed_views, :list, default: []
  attr :view_grants, :list, default: []
  attr :groups, :list, default: []
  attr :share_key, :integer, default: 0

  attr :favourites, :any,
    default: nil,
    doc: "the reader's favourites, from `Slipdock.Favourites.marks/1`"

  slot :leading, doc: "rendered first, before the view's own controls: the view switcher"
  slot :trailing, doc: "rendered last, right of Views: the board's own buttons (chat, its menu)"

  def swim_toolbar(assigns) do
    assigns = assign(assigns, section_title: @section_title)

    ~H"""
    <.view_toolbar
      mode={@mode}
      board={@board}
      shown={@grid.shown}
      hidden={@grid.hidden}
      form={if(!@view_only, do: "swim-config")}
    >
      <:switcher :if={@leading != []}>{render_slot(@leading)}</:switcher>
      <:shared :if={@view_only}>
        <.shared_view_label board={@board} view={@view} allowed_views={@allowed_views} />
      </:shared>
      <:search :if={!@view_only}>
        <.search_box
          id="swim-search"
          q={@config.q}
          clear={JS.push("swim_set", value: %{key: "q", value: ""})}
          class="relative min-w-0 flex-1 sm:flex-none"
        >
          <.search_input
            value={@config.q}
            placeholder="Search…"
            phx-debounce="300"
            trail={1}
            class="w-full sm:w-44"
            autocomplete="off"
          />
        </.search_box>
      </:search>
      <:filter :if={!@view_only}>
        <.swim_filter_menu board={@board} config={@config} section_title={@section_title} />
      </:filter>
      <:nav :if={!@view_only and @nav}>
        <.swim_date_nav nav={@nav} />
      </:nav>
      <:own :if={!@view_only}>
        <.swim_axis_controls mode={@mode} board={@board} config={@config} />
        <.swim_scale_selects mode={@mode} board={@board} config={@config} grid={@grid} />

        <span class="hidden h-5 w-px bg-base-300 sm:block"></span>

        <.swim_sort_control board={@board} config={@config} />
        <.swim_export_legend mode={@mode} board={@board} config={@config} view={@view} />
      </:own>
      <:display :if={!@view_only}>
        <.display_menu
          mode={@mode}
          config={@config}
          board={@board}
          card_view_names={@card_view_names}
        />
      </:display>
      <:views>
        <.view_controls
          board={@board}
          mode={@mode}
          view={@view}
          dirty={@dirty}
          can_write={@can_write}
          can_manage={@can_manage}
          view_only={@view_only}
          view_grants={@view_grants}
          groups={@groups}
          share_key={@share_key}
          form_key={@form_key}
          favourites={@favourites}
        />
      </:views>
      <:actions :if={@trailing != []}>{render_slot(@trailing)}</:actions>
    </.view_toolbar>
    """
  end

  attr :board, :any, required: true
  attr :view, :any, default: nil
  attr :allowed_views, :list, required: true

  defp shared_view_label(assigns) do
    ~H"""
    <div class="flex items-center gap-2 text-sm">
      <.icon name="hero-lock-closed" class="size-4 text-base-content/50" />
      <span class="text-base-content/60">Shared view</span>
      <span class="font-semibold">{@view && @view.name}</span>
      <span :if={length(@allowed_views) > 1} class="dropdown">
        <div tabindex="0" role="button" class="btn btn-ghost btn-xs">
          Switch <.icon name="hero-chevron-down" class="size-3" />
        </div>
        <ul
          tabindex="0"
          class="menu dropdown-content z-30 mt-1 w-56 rounded-xl bg-base-100 p-1 shadow-lg ring-1 ring-base-content/10"
        >
          <li :for={v <- @allowed_views}><.link patch={view_path(@board, v)}>{v.name}</.link></li>
        </ul>
      </span>
    </div>
    """
  end

  attr :board, :any, required: true
  attr :config, Config, required: true
  attr :section_title, :string, required: true

  defp swim_filter_menu(assigns) do
    ~H"""
    <div class="dropdown">
      <div
        tabindex="0"
        role="button"
        class={["btn btn-ghost btn-sm gap-1", Config.filtering?(@config) && "text-primary"]}
        title="Filter"
      >
        <.icon name="hero-funnel" class="size-4" />
        <span class="hidden sm:inline">Filter</span>
        <span :if={Config.filtering?(@config)} class="badge badge-primary badge-xs">
          {Config.active_filter_count(@config)}
        </span>
      </div>
      <div
        tabindex="0"
        class="dropdown-content z-30 mt-2 w-80 space-y-4 rounded-2xl bg-base-100 p-4 shadow-xl ring-1 ring-base-content/10"
      >
        <.filter_chip_sections board={@board} config={@config} section_title={@section_title} />
        <.filter_radio_sections config={@config} section_title={@section_title} />
        <.cover_colour_filter config={@config} section_title={@section_title} />
        <.view_field_filters
          :if={(Map.get(@board, :fields) || []) != []}
          fields={@board.fields}
          kept={@config.field_filters}
          section_title={@section_title}
        />
        <button
          :if={Config.filtering?(@config)}
          type="button"
          class="btn btn-ghost btn-xs w-full"
          phx-click="swim_clear_filters"
        >
          Clear all filters
        </button>
      </div>
    </div>
    """
  end

  attr :board, :any, required: true
  attr :config, Config, required: true
  attr :section_title, :string, required: true

  defp filter_chip_sections(assigns) do
    ~H"""
    <%!-- Cards, documents (a card whose whole content is its file) and
          wiki pages placed in a list. See `Slipdock.Kinds`. --%>
    <div>
      <p class={["mb-1.5", @section_title]}>Kind</p>
      <div class="flex flex-wrap gap-1">
        <label :for={{kind, label} <- Slipdock.Kinds.all()} class="cursor-pointer">
          <input
            type="checkbox"
            name="kinds[]"
            value={kind}
            checked={kind in @config.kinds}
            class="peer sr-only"
          />
          <span class="btn btn-xs btn-ghost peer-checked:btn-primary">
            <.icon name={kind_icon(kind)} class="size-3.5" /> {label}
          </span>
        </label>
      </div>
    </div>
    <div :if={@board.tags != []}>
      <p class={["mb-1.5", @section_title]}>Tags</p>
      <div class="flex flex-wrap gap-1.5">
        <label :for={tag <- @board.tags} class="cursor-pointer">
          <input
            type="checkbox"
            name="tags[]"
            value={tag.id}
            checked={tag.id in @config.tags}
            class="peer sr-only"
          />
          <span class="block rounded-md opacity-60 ring-2 ring-transparent ring-offset-1 ring-offset-base-100 transition hover:opacity-100 peer-checked:opacity-100 peer-checked:ring-primary">
            <.tag_chip tag={tag} />
          </span>
        </label>
      </div>
    </div>
    <div>
      <p class={["mb-1.5", @section_title]}>Priority</p>
      <div class="flex flex-wrap gap-1">
        <label :for={p <- ~w(critical high medium low none)} class="cursor-pointer">
          <input
            type="checkbox"
            name="priorities[]"
            value={p}
            checked={p in @config.priorities}
            class="peer sr-only"
          />
          <span class="btn btn-xs btn-ghost peer-checked:btn-primary">
            <.priority_badge priority={p} /> {priority_label(p)}
          </span>
        </label>
      </div>
    </div>
    <div>
      <p class={["mb-1.5", @section_title]}>Flags</p>
      <div class="flex flex-wrap gap-1">
        <label :for={{flag, label, icon, _, _} <- flags()} class="cursor-pointer">
          <input
            type="checkbox"
            name="flags[]"
            value={flag}
            checked={flag in @config.flags}
            class="peer sr-only"
          />
          <span class="btn btn-xs btn-ghost peer-checked:btn-primary">
            <.icon name={icon} class="size-3.5" /> {label}
          </span>
        </label>
      </div>
    </div>
    <div>
      <p class={["mb-1.5", @section_title]}>Lists</p>
      <div class="flex flex-wrap gap-1">
        <label :for={col <- @board.columns} class="cursor-pointer">
          <input
            type="checkbox"
            name="columns[]"
            value={col.id}
            checked={col.id in @config.columns}
            class="peer sr-only"
          />
          <span class="btn btn-xs btn-ghost peer-checked:btn-primary">{col.name}</span>
        </label>
      </div>
    </div>
    """
  end

  attr :config, Config, required: true
  attr :section_title, :string, required: true

  defp filter_radio_sections(assigns) do
    ~H"""
    <div>
      <p class={["mb-1.5", @section_title]}>Due</p>
      <div class="flex flex-wrap gap-1">
        <label :for={{value, label} <- Config.dues()} class="cursor-pointer">
          <input
            type="radio"
            name="due"
            value={value}
            checked={(@config.due || "") == value}
            class="peer sr-only"
          />
          <span class="btn btn-xs btn-ghost peer-checked:btn-primary">{label}</span>
        </label>
      </div>
    </div>
    <div>
      <p class={["mb-1.5", @section_title]}>Status</p>
      <div class="flex flex-wrap gap-1">
        <label :for={{value, label} <- Config.dones()} class="cursor-pointer">
          <input
            type="radio"
            name="done"
            value={value}
            checked={@config.done == value}
            class="peer sr-only"
          />
          <span class="btn btn-xs btn-ghost peer-checked:btn-primary">{label}</span>
        </label>
      </div>
    </div>
    <div>
      <p class={["mb-1.5", @section_title]}>Dependencies</p>
      <div class="flex flex-wrap gap-1">
        <label :for={{value, label} <- Config.deps()} class="cursor-pointer">
          <input
            type="radio"
            name="deps"
            value={value}
            checked={(@config.deps || "") == value}
            class="peer sr-only"
          />
          <span class="btn btn-xs btn-ghost peer-checked:btn-primary">{label}</span>
        </label>
      </div>
    </div>
    """
  end

  attr :config, Config, required: true
  attr :section_title, :string, required: true

  defp cover_colour_filter(assigns) do
    ~H"""
    <div>
      <p class={["mb-1.5", @section_title]}>Cover colour</p>
      <div class="flex flex-wrap gap-1.5">
        <label :for={{name, label} <- Palette.all()} class="cursor-pointer" title={label}>
          <input
            type="checkbox"
            name="colors[]"
            value={name}
            checked={name in @config.colors}
            class="peer sr-only"
          />
          <span class={[
            "block size-5 rounded-full opacity-60 ring-offset-2 ring-offset-base-100 transition hover:opacity-100 peer-checked:opacity-100 peer-checked:ring-2 peer-checked:ring-base-content",
            Palette.dot(name)
          ]}></span>
        </label>
        <label class="cursor-pointer" title="No cover">
          <input
            type="checkbox"
            name="colors[]"
            value="none"
            checked={"none" in @config.colors}
            class="peer sr-only"
          />
          <span class="flex size-5 items-center justify-center rounded-full opacity-60 ring-1 ring-base-content/30 ring-offset-2 ring-offset-base-100 peer-checked:opacity-100 peer-checked:ring-2 peer-checked:ring-base-content">
            <.icon name="hero-no-symbol" class="size-3 opacity-60" />
          </span>
        </label>
      </div>
    </div>
    """
  end

  attr :nav, :map, required: true

  defp swim_date_nav(assigns) do
    ~H"""
    <div :if={@nav} class="toolbar-nav flex items-center gap-1">
      <div class="join">
        <button
          type="button"
          class="btn btn-ghost btn-sm btn-square join-item"
          phx-click="swim_set"
          phx-value-key="date"
          phx-value-value={@nav.prev}
          value={@nav.prev}
          title="Earlier"
        >
          <.icon name="hero-chevron-left" class="size-4" />
        </button>
        <button
          type="button"
          class="btn btn-ghost btn-sm join-item"
          phx-click="swim_set"
          phx-value-key="date"
          phx-value-value=""
          value=""
          title="Back to today"
        >
          Today
        </button>
        <button
          type="button"
          class="btn btn-ghost btn-sm btn-square join-item"
          phx-click="swim_set"
          phx-value-key="date"
          phx-value-value={@nav.next}
          value={@nav.next}
          title="Later"
        >
          <.icon name="hero-chevron-right" class="size-4" />
        </button>
      </div>
      <span id="swim-nav-title" class="whitespace-nowrap text-sm font-semibold">{@nav.title}</span>
    </div>
    """
  end

  attr :mode, :atom, required: true
  attr :board, :any, required: true
  attr :config, Config, required: true

  defp swim_axis_controls(assigns) do
    ~H"""
    <%= cond do %>
      <% @mode == :swimlanes -> %>
        <.axis_select
          board={@board}
          name="rows"
          label="Rows"
          value={@config.rows}
          icon="hero-bars-3"
        />
        <.axis_select
          board={@board}
          name="cols"
          label="Columns"
          value={@config.cols}
          icon="hero-view-columns"
        />
      <% @mode == :calendar -> %>
        <label class="flex items-center gap-1.5">
          <.icon name="hero-calendar-days" class="size-4 text-base-content/50" />
          <span class="own-label sr-only">Span</span>
          <select name="unit" class="select field w-auto" title="Show a month or a week">
            <option
              :for={{value, label} <- Slipdock.Calendar.units()}
              value={value}
              selected={value == Slipdock.Calendar.unit(@config)}
            >
              {label}
            </option>
          </select>
        </label>
      <% @mode in [:outline, :prioritise] -> %>
        <span></span>
      <% @mode == :narrative -> %>
        <.axis_select
          board={@board}
          name="rows"
          label="Group by"
          value={@config.rows}
          icon="hero-bars-3"
        />
        <label class="flex items-center gap-1.5">
          <.icon name="hero-clock" class="size-4 text-base-content/50" />
          <span class="own-label sr-only">Span</span>
          <select name="span" class="select field w-auto" title="How far back to look">
            <option
              :for={{value, label} <- Slipdock.Narrative.spans()}
              value={value}
              selected={value == @config.span}
            >
              {label}
            </option>
          </select>
        </label>
        <label
          class="flex items-center gap-1 text-xs text-base-content/60"
          title="Start of the range (leave empty for the span)"
        >
          <span class="own-pad hidden"></span>
          <span class="own-label">from</span>
          <.date_field
            id="narrative-from"
            name="from"
            value={@config.from}
            placeholder="The start"
          />
        </label>
        <label
          class="flex items-center gap-1 text-xs text-base-content/60"
          title="End of the range (leave empty for today)"
        >
          <span class="own-pad hidden"></span>
          <span class="own-label">to</span>
          <.date_field id="narrative-to" name="to" value={@config.to} placeholder="Today" />
        </label>
      <% true -> %>
        <.axis_select
          board={@board}
          name="rows"
          label="Group by"
          value={@config.rows}
          icon="hero-bars-3"
        />
    <% end %>
    """
  end

  attr :mode, :atom, required: true
  attr :board, :any, required: true
  attr :config, Config, required: true
  attr :grid, :map, required: true

  defp swim_scale_selects(assigns) do
    ~H"""
    <label
      :if={@mode == :outline or (@mode == :timeline and (@grid[:levels] || 1) > 1)}
      class="flex items-center gap-1.5"
    >
      <.icon name="hero-bars-arrow-down" class="size-4 text-base-content/50" />
      <span class="own-label sr-only">Levels</span>
      <select
        name="depth"
        class="select field w-auto"
        title="How many levels of subcards to show"
      >
        <option
          :for={
            {value, label} <-
              Slipdock.Outline.depths(@grid[:levels] || 1, depth_int(@config.depth))
          }
          value={value}
          selected={value == @config.depth}
        >
          {label}
        </option>
      </select>
    </label>

    <label
      :if={
        @mode == :timeline or
          (Enum.member?([:swimlanes, :table], @mode) and Config.uses_dates?(@config, @board))
      }
      class="flex items-center gap-1.5"
    >
      <.icon
        name={if @mode == :timeline, do: "hero-magnifying-glass-plus", else: "hero-calendar-days"}
        class="size-4 text-base-content/50"
      />
      <span class="own-label sr-only">{if @mode == :timeline, do: "Zoom", else: "Group dates by"}</span>
      <select
        name="unit"
        class="select field w-auto"
        title={if @mode == :timeline, do: "Zoom: the size of one step", else: "Group dates by"}
      >
        <option
          :for={{value, label} <- Config.units()}
          value={value}
          selected={value == @config.unit}
        >
          {label}
        </option>
      </select>
    </label>
    """
  end

  attr :board, :any, required: true
  attr :config, Config, required: true

  defp swim_sort_control(assigns) do
    ~H"""
    <%!-- Sort and its direction are one row (#3648). --%>
    <div class="own-row flex items-center gap-1.5">
      <.icon name="hero-arrows-up-down" class="size-4 text-base-content/50" />
      <label for="view-sort" class="own-label sr-only">Sort by</label>
      <span class="own-ctl flex items-center gap-1">
        <select
          id="view-sort"
          name="sort"
          class="select field w-auto"
          title="Sort cards within each cell"
        >
          <option
            :for={{value, label} <- Config.sorts(@board)}
            value={value}
            selected={value == @config.sort}
          >
            {label}
          </option>
        </select>
        <button
          type="button"
          class="btn btn-ghost btn-sm btn-square"
          phx-click="swim_set"
          phx-value-key="dir"
          phx-value-value={if @config.dir == "asc", do: "desc", else: "asc"}
          value={if @config.dir == "asc", do: "desc", else: "asc"}
          title={
            if @config.dir == "asc",
              do: "Ascending — click for descending",
              else: "Descending — click for ascending"
          }
        >
          <.icon
            name={if @config.dir == "asc", do: "hero-bars-arrow-up", else: "hero-bars-arrow-down"}
            class="size-4"
          />
        </button>
      </span>
    </div>
    """
  end

  attr :mode, :atom, required: true
  attr :board, :any, required: true
  attr :config, Config, required: true
  attr :view, :any, default: nil

  defp swim_export_legend(assigns) do
    ~H"""
    <a
      :if={@mode == :table}
      href={
        ~p"/boards/#{@board}/export.csv?#{if(@view, do: [view: @view.id], else: []) ++ Config.to_query(@config, Config.defaults("table"))}"
      }
      class="btn btn-ghost btn-sm gap-1"
      title="Download these rows as CSV"
      download
    >
      <.icon name="hero-arrow-down-tray" class="size-4" /> CSV
    </a>
    <div
      :if={Enum.member?([:timeline, :swimlanes], @mode) and @config.color_by != "cover"}
      id="color-legend"
      class="flex flex-wrap items-center gap-x-2.5 gap-y-1 rounded-full bg-base-200/70 px-2.5 py-1 text-2xs text-base-content/70"
      title={"Coloured by #{String.downcase(Config.coloring_label(@config.color_by))}"}
    >
      <span
        :for={{color, label} <- Slipdock.Coloring.legend(@board, @config.color_by)}
        class="flex items-center gap-1"
      >
        <span class={["size-2.5 rounded-full", Slipdock.Palette.dot(color)]}></span>{label}
      </span>
      <span :if={Slipdock.Coloring.legend(@board, @config.color_by) == []} class="italic">
        Nothing to colour yet
      </span>
    </div>
    """
  end

  attr :id, :string, required: true, doc: "the box's id; its button's is this plus `-toggle`"
  attr :q, :string, default: nil, doc: "the current query: a box with one in it stays open"
  attr :class, :any, default: nil
  attr :clear, JS, default: nil, doc: "what the X at the box's right edge does: empties the query"
  slot :inner_block, required: true

  @doc """
  A toolbar's search box which, on a phone, folds away behind a one-tap
  magnifying glass: a full-width input is a whole row of a toolbar on a
  screen with room for a few. Tapping it opens the box and puts the cursor
  in it. A box with a query in it is never folded, so a filter is never
  hidden. From `sm` up the box is simply there and the button is gone.

  Given `clear`, a box with a query in it has an X at its right edge that
  empties it, so a search is undone in one tap rather than by selecting and
  deleting the text.
  """
  def search_box(assigns) do
    open =
      JS.add_class("search-open", to: "##{assigns.id}")
      |> JS.hide(to: "##{assigns.id}-toggle")
      |> JS.focus(to: "##{assigns.id} input")

    assigns = assign(assigns, open: open, query?: not Enum.member?([nil, ""], assigns.q))

    ~H"""
    <button
      :if={!@query?}
      id={"#{@id}-toggle"}
      type="button"
      phx-click={@open}
      class="btn btn-ghost btn-sm btn-square shrink-0 sm:hidden"
      title="Quick search"
      aria-label="Quick search"
      aria-controls={@id}
    >
      <.icon name="hero-magnifying-glass" class="size-5" />
    </button>
    <div id={@id} class={["search-box relative", @query? && "search-open", @class]}>
      {render_slot(@inner_block)}
      <button
        :if={@query? && @clear}
        id={"#{@id}-clear"}
        type="button"
        phx-click={@clear}
        class="btn btn-ghost btn-xs btn-circle absolute right-1 top-1/2 -translate-y-1/2 text-base-content/50"
        title="Clear the search"
        aria-label="Clear the search"
      >
        <.icon name="hero-x-mark" class="size-4" />
      </button>
    </div>
    """
  end

  attr :target, :string, required: true, doc: "the `.tools` group this button opens"

  @doc false
  # The "Options" button: on a phone it reveals the toolbar's second rank of
  # controls, which would otherwise be four rows of selects above a board you
  # are trying to read. Client-side — which controls are showing is no
  # business of the server's, and a round trip per tap would feel like one.
  defp tools_toggle(assigns) do
    click =
      JS.toggle_class("tools-open", to: assigns.target)
      |> JS.toggle_class("btn-active", to: "#tools-toggle")

    assigns = assign(assigns, click: click)

    ~H"""
    <button
      id="tools-toggle"
      type="button"
      phx-click={@click}
      class="btn btn-ghost btn-sm btn-square shrink-0 sm:hidden"
      title="More view options"
      aria-label="More view options"
    >
      <.icon name="hero-adjustments-horizontal" class="size-4" />
    </button>
    """
  end

  attr :view, :string, required: true, doc: ~s("table", "outline" or "prioritise")
  attr :config, Config, required: true
  attr :board, :any, required: true
  attr :section_title, :any, required: true
  attr :size_label, :string, required: true

  # The Display menu's Columns (#3665): every column a view can show but the
  # outline's and Prioritise's card (the table's title is among them, #3748),
  # in the reader's order, each with a box to show it and a grip to
  # drag it (or press ↑/↓ on) into place. The table's shown columns are
  # `fields[]` (or `fields_compact[]`), sent in the order they are drawn after
  # an empty one, so unticking every box still sends the list; the
  # outline's and Prioritise's are `outline_cols[]` / `prio_cols[]`, with a
  # `-key` before each box so an unticked one is kept, hidden, in its place.
  defp columns_chooser(assigns) do
    table? = assigns.view == "table"

    name =
      if table?,
        do: "#{Config.cols_key(assigns.config, "table")}[]",
        else: "#{Config.cols_key(assigns.config, assigns.view)}[]"

    assigns =
      assign(assigns,
        table?: table?,
        name: name,
        order: Slipdock.ViewColumns.order(assigns.config, assigns.view, assigns.board),
        dom_id:
          if(table?,
            do: "display-fields-#{assigns.size_label}",
            else: "display-cols-#{assigns.view}"
          )
      )

    ~H"""
    <div id={@dom_id}>
      <p class={["mb-1.5", @section_title]}>
        Columns{if @table?, do: " · #{@size_label}"}
      </p>
      <input :if={@table?} type="hidden" name={@name} value="" />
      <ul
        id={"#{@dom_id}-list"}
        class="max-h-72 space-y-0.5 overflow-y-auto"
        phx-hook="Sortable"
        data-id={@view}
        data-group={"cols-#{@view}"}
        data-event="col_move"
        data-handle=".col-grip"
        data-keep-focus="true"
      >
        <li
          :for={{key, label, shown?} <- @order}
          id={"col-#{@view}-#{String.replace(key, ":", "-")}"}
          data-id={key}
          class="flex items-center gap-1 rounded-field text-sm hover:bg-base-200/60"
        >
          <button
            type="button"
            class="col-grip btn btn-ghost btn-xs btn-square cursor-grab touch-none"
            id={"col-grip-#{@view}-#{String.replace(key, ":", "-")}"}
            title={"Drag to move #{label}, or press ↑ or ↓"}
            aria-label={"Move #{label}"}
            phx-keydown="col_key"
            phx-value-view={@view}
            phx-value-col={key}
          >
            <.icon name="hero-bars-2" class="size-3.5 text-base-content/50" />
          </button>
          <label class="flex flex-1 cursor-pointer items-center gap-2 py-0.5">
            <input :if={!@table?} type="hidden" name={@name} value={"-" <> key} />
            <%!-- An id, so the Sortable hook gives the box its focus back
                  when the patch moves its row and the menu stays open. --%>
            <input
              type="checkbox"
              id={"col-box-#{@view}-#{String.replace(key, ":", "-")}"}
              name={@name}
              value={key}
              checked={shown?}
              class="checkbox"
            />
            {label}
          </label>
        </li>
      </ul>
      <p class="mt-1.5 text-xs text-base-content/60">
        {if @table?,
          do: "Comfortable and compact tables each keep their own columns.",
          else: "Drag to reorder."} Drag a heading's edge to resize; double-click it to reset.
      </p>
    </div>
    """
  end

  attr :mode, :atom, required: true
  attr :config, Config, required: true

  @doc """
  The Display dropdown: card size, then what a card shows (or which columns a
  table has) at that size. Comfortable and compact each keep their own set,
  so the chooser edits the one currently in use.
  """
  attr :board, :any, default: %{}
  attr :card_view_names, :list, default: [], doc: "the reader's named card views (#2031)"

  def display_menu(assigns) do
    compact? = assigns.config.density == "compact"

    assigns =
      assign(assigns,
        section_title: @section_title,
        compact?: compact?,
        size_label: if(compact?, do: "compact", else: "comfortable")
      )

    ~H"""
    <div id="display-menu" class="dropdown" phx-hook="DropdownAlign">
      <%!-- Only the icon on a phone (#1717), so the toolbar fits one row. --%>
      <div
        tabindex="0"
        role="button"
        class="btn btn-ghost btn-sm gap-1 max-sm:btn-square"
        title="Display options"
        aria-label="Display options"
      >
        <.icon name="hero-adjustments-horizontal" class="size-4" />
        <span class="hidden sm:inline">Display</span>
      </div>
      <div
        tabindex="0"
        class="dropdown-content z-30 mt-2 w-72 max-w-[calc(100vw-1rem)] space-y-4 rounded-2xl bg-base-100 p-4 shadow-xl ring-1 ring-base-content/10"
      >
        <div :if={@mode != :narrative}>
          <p class={["mb-1.5", @section_title]}>Card size</p>
          <div class="flex gap-1">
            <label :for={{value, label} <- Config.densities()} class="cursor-pointer">
              <input
                type="radio"
                name="density"
                value={value}
                checked={@config.density == value}
                class="peer sr-only"
              />
              <span class="btn btn-xs btn-ghost peer-checked:btn-primary">{label}</span>
            </label>
          </div>
        </div>
        <div :if={@mode in [:board, :swimlanes]} id="display-width">
          <p class={["mb-1.5", @section_title]}>List width</p>
          <div class="flex flex-wrap gap-1">
            <label :for={{value, label} <- Config.widths()} class="cursor-pointer">
              <input
                type="radio"
                name="width"
                value={value}
                checked={@config.width == value}
                class="peer sr-only"
              />
              <span class="btn btn-xs btn-ghost peer-checked:btn-primary">{label}</span>
            </label>
          </div>
        </div>
        <div :if={@mode == :calendar}>
          <p class={["mb-1.5", @section_title]}>Place cards on</p>
          <div class="flex gap-1">
            <label :for={{value, label} <- Slipdock.Calendar.places()} class="cursor-pointer">
              <input
                type="radio"
                name="place"
                value={value}
                checked={Slipdock.Calendar.place(@config) == value}
                class="peer sr-only"
              />
              <span class="btn btn-xs btn-ghost peer-checked:btn-primary">{label}</span>
            </label>
          </div>
          <p class="mt-1 text-xs text-base-content/60">
            A card with only one date sits on that date either way.
          </p>
        </div>
        <div :if={@mode in [:timeline, :swimlanes]}>
          <p class={["mb-1.5", @section_title]}>Colour by</p>
          <select name="color_by" class="select field w-full" title="What colours each card">
            <option
              :for={{key, label} <- Config.colorings()}
              value={key}
              selected={@config.color_by == key}
            >
              {label}
            </option>
          </select>
        </div>
        <.columns_chooser
          :if={@mode in [:table, :outline, :prioritise]}
          view={Atom.to_string(@mode)}
          config={@config}
          board={@board}
          section_title={@section_title}
          size_label={@size_label}
        />
        <div :if={@mode == :narrative} id="display-tell">
          <p class={["mb-1.5", @section_title]}>Tell</p>
          <input type="hidden" name="tell[]" value="" />
          <div class="grid grid-cols-2 gap-x-2 gap-y-1">
            <label
              :for={{key, label} <- Config.tell_events()}
              class={[
                "flex cursor-pointer items-center gap-2 text-sm",
                key == "comment_text" && "pl-5"
              ]}
            >
              <input
                type="checkbox"
                name="tell[]"
                value={key}
                checked={key in @config.tell}
                class="checkbox"
              />
              {label}
            </label>
          </div>
          <p class={["mb-1.5 mt-3", @section_title]}>Also show</p>
          <div class="grid grid-cols-1 gap-y-1">
            <label
              :for={{key, label} <- Config.tell_sections()}
              class="flex cursor-pointer items-center gap-2 text-sm"
            >
              <input
                type="checkbox"
                name="tell[]"
                value={key}
                checked={key in @config.tell}
                class="checkbox"
              />
              {label}
            </label>
          </div>
        </div>
        <%!-- What a card shows is the reader's card views (#2031), kept on
              the server per board and list; the menu keeps the quick switch. --%>
        <div :if={not Enum.member?([:table, :narrative], @mode)} id="display-card-view">
          <p class={["mb-1.5", @section_title]}>Show on cards</p>
          <div class="flex flex-wrap items-center gap-1">
            <button
              type="button"
              id="toggle-show-all"
              phx-click="toggle_show_all"
              class={[
                "btn btn-xs",
                if(Config.show_all?(@config), do: "btn-primary", else: "btn-ghost")
              ]}
              aria-pressed={to_string(Config.show_all?(@config))}
              title="Show every element on the cards' fronts, whatever your card views say"
            >
              <.icon
                name={if Config.show_all?(@config), do: "hero-eye", else: "hero-eye-slash"}
                class="size-3.5"
              /> Show all
            </button>
            <.link
              :if={is_integer(Map.get(@board, :id))}
              navigate={~p"/card-views?#{[board: @board.id]}"}
              id="edit-card-views"
              class="btn btn-ghost btn-xs gap-1"
            >
              <.icon name="hero-rectangle-stack" class="size-3.5" /> Card views…
            </.link>
          </div>
          <p class="mt-1 text-xs text-base-content/60">
            Choose what cards show, for every board, this board or one list.
          </p>
          <label
            :if={@card_view_names != [] or Config.card_view(@config)}
            id="display-view-card-view"
            class="mt-2 block"
          >
            <span class="field-label">Card view for this view</span>
            <select name="card_view" class="select field mt-1 w-full">
              <option value="">None: your levels decide</option>
              <option
                :for={name <- Enum.uniq(@card_view_names ++ List.wrap(Config.card_view(@config)))}
                value={name}
                selected={Config.card_view(@config) == name}
              >
                {name}
              </option>
            </select>
          </label>
        </div>
        <label
          :if={not Enum.member?([:board, :calendar, :outline], @mode)}
          class="flex cursor-pointer items-center gap-2"
        >
          <input type="hidden" name="empty" value="hide" />
          <input
            type="checkbox"
            name="empty"
            value="show"
            checked={@config.empty == "show"}
            class="toggle"
          />
          <span>
            Show empty groups
            <span class="block text-xs text-base-content/50">Also fills gaps between dates</span>
          </span>
        </label>
        <label
          :if={Enum.member?([:swimlanes, :table, :outline], @mode)}
          id="display-snoozed"
          class="flex cursor-pointer items-center gap-2"
        >
          <input type="hidden" name="snoozed" value="hide" />
          <input
            type="checkbox"
            name="snoozed"
            value="show"
            checked={@config.snoozed == "show"}
            class="toggle"
          />
          <span>
            Show snoozed
            <span class="block text-xs text-base-content/50">Cards hidden until a later day, faded</span>
          </span>
        </label>
      </div>
    </div>
    """
  end

  attr :board, :any, required: true
  attr :view, :any, default: nil
  attr :dirty, :boolean, default: false
  attr :can_write, :boolean, default: true
  attr :can_manage, :boolean, default: false
  attr :view_only, :boolean, default: false
  attr :view_grants, :list, default: []
  attr :groups, :list, default: []
  attr :share_key, :integer, default: 0
  attr :form_key, :integer, required: true
  attr :mode, :atom, default: :swimlanes, doc: "the mode whose defaults Reset returns to"

  attr :favourites, :any,
    default: nil,
    doc: "the reader's favourites, from `Slipdock.Favourites.marks/1`"

  @doc "The loaded-view pill (with update/revert) and the Views dropdown."
  def view_controls(assigns) do
    assigns = assign(assigns, section_title: @section_title)

    ~H"""
    <div
      :if={@view}
      class="flex items-center gap-1 rounded-full bg-base-200 py-0.5 pl-3 pr-1 text-xs"
    >
      <.icon name="hero-bookmark-solid" class="size-3.5 text-primary" />
      <span class="max-w-40 truncate font-medium">{@view.name}</span>
      <span :if={@dirty} class="badge badge-warning badge-xs">modified</span>
      <button
        :if={@dirty and @can_write}
        type="button"
        class="btn btn-primary btn-xs"
        phx-click="swim_update_view"
        title="Save these settings to the view"
      >
        Update
      </button>
      <.link
        :if={@dirty}
        patch={view_path(@board, @view)}
        class="btn btn-ghost btn-xs"
        title="Discard changes"
      >
        Revert
      </.link>
    </div>

    <div :if={!@view_only} class="dropdown dropdown-end">
      <div tabindex="0" role="button" class="btn btn-ghost btn-sm gap-1" title="Saved views">
        <.icon name="hero-bookmark" class="size-4" />
        <span class="hidden sm:inline">Views</span>
        <.icon name="hero-chevron-down" class="size-3" />
      </div>
      <div
        tabindex="0"
        class="dropdown-content z-30 mt-2 w-72 space-y-3 rounded-2xl bg-base-100 p-3 shadow-xl ring-1 ring-base-content/10"
      >
        <p :if={@board.saved_views == []} class="px-1 text-xs text-base-content/60">
          No saved views yet. Configure the grid, then save it below.
        </p>
        <ul :if={@board.saved_views != []} class="menu p-0 text-sm">
          <li :for={v <- @board.saved_views} class="flex-row items-center">
            <.link
              patch={view_path(@board, v)}
              class={["min-w-0 flex-1", @view && @view.id == v.id && "menu-active"]}
            >
              <.icon name={mode_icon(v.config["mode"])} class="size-4 shrink-0" />
              <span class="truncate">{v.name}</span>
            </.link>
            <.favourite_toggle kind="view" id={v.id} name={v.name} marks={@favourites} class="p-1.5" />
          </li>
        </ul>
        <.link
          patch={view_mode_path(@board, @mode)}
          class="btn btn-ghost btn-xs w-full justify-start gap-1.5 font-normal"
          title="Put every option back to this view's defaults"
        >
          <.icon name="hero-arrow-uturn-left" class="size-3.5" /> Reset to defaults
        </.link>
        <div
          :if={@can_manage and not is_nil(@view)}
          class="space-y-2 border-t border-base-content/10 pt-3"
        >
          <p class={["px-1", @section_title]}>Share “{@view.name}”</p>
          <p class="px-1 text-xs text-base-content/50">
            People who only have this view see the cards it selects, nothing else.
          </p>
          <.share_panel
            resource="view"
            grants={@view_grants}
            groups={@groups}
            can_manage={true}
            form_key={@share_key}
            compact
          />
          <div class="space-y-1 px-1 pt-1">
            <p class={@section_title}>Public link</p>
            <button
              :if={is_nil(@view.public_token)}
              type="button"
              class="btn btn-xs gap-1"
              phx-click="swim_publish_view"
              title="Anyone with the link can read this view, without signing in"
            >
              <.icon name="hero-globe-alt" class="size-3.5" /> Publish read-only link
            </button>
            <div :if={@view.public_token} class="flex items-center gap-1">
              <input
                type="text"
                readonly
                value={url(~p"/p/#{@view.public_token}")}
                class="input field min-w-0 flex-1 field-mono"
                onclick="this.select()"
                aria-label="Public link"
              />
              <a
                href={~p"/p/#{@view.public_token}"}
                target="_blank"
                class="btn btn-ghost btn-xs btn-square"
                title="Open the public page"
              >
                <.icon name="hero-arrow-top-right-on-square" class="size-3.5" />
              </a>
              <button
                type="button"
                class="btn btn-ghost btn-error btn-xs"
                phx-click="swim_unpublish_view"
                data-confirm="Withdraw the public link? Anyone using it will lose access."
              >
                Unpublish
              </button>
            </div>
            <p :if={@view.public_token} class="text-xs text-base-content/50">
              Readers see the cards this view selects, live, and nothing else.
            </p>
          </div>
        </div>
        <div
          :if={@can_write and not is_nil(@view)}
          class="space-y-2 border-t border-base-content/10 pt-3"
        >
          <p class={["px-1", @section_title]}>Current view</p>
          <form phx-submit="swim_rename_view" class="flex gap-1">
            <input
              type="text"
              name="name"
              value={@view.name}
              class="input field flex-1"
              aria-label="View name"
              required
            />
            <button type="submit" class="btn btn-xs">Rename</button>
          </form>
          <div class="flex items-center gap-1">
            <button
              :if={@dirty}
              type="button"
              class="btn btn-primary btn-xs"
              phx-click="swim_update_view"
            >
              Update with current settings
            </button>
            <button
              type="button"
              class="btn btn-ghost btn-error btn-xs"
              phx-click="swim_delete_view"
              data-confirm={"Delete view “#{@view.name}”?"}
            >
              <.icon name="hero-trash" class="size-3.5" /> Delete
            </button>
          </div>
        </div>
        <form
          :if={@can_write}
          id={"swim-save-view-#{@form_key}"}
          phx-submit="swim_save_view"
          class="space-y-2 border-t border-base-content/10 pt-3"
        >
          <p class={["px-1", @section_title]}>Save current settings as a view</p>
          <div class="flex gap-1">
            <input
              type="text"
              name="name"
              placeholder="View name"
              class="input field flex-1"
              autocomplete="off"
              required
            />
            <button type="submit" class="btn btn-primary btn-xs">Save</button>
          </div>
        </form>
      </div>
    </div>
    """
  end

  @doc "The URL that opens a saved view in the mode it was saved from."
  def view_path(board, view), do: view_mode_path(board, view.config["mode"], view: view.id)

  @doc """
  The URL of a view mode (an atom or the string stored in a saved view) with
  a query; with none, the mode at its defaults.
  """
  def view_mode_path(board, mode, query \\ []) do
    {_mode, suffix, _label, _icon, _title, _key} = mode_tab(mode)

    # The board's own verified route carries the query, so it is encoded as
    # every other `~p` is (sorted in tests); the view's suffix goes in after
    # the board.
    base = ~p"/boards/#{board}"
    String.replace_prefix(~p"/boards/#{board}?#{query}", base, base <> suffix)
  end

  @doc """
  Where opening `board` lands: the view it is set to open on
  (`Slipdock.Boards.Board.home_view/1`), its wiki included.
  """
  def board_home_path(board) do
    case Slipdock.Boards.Board.home_view(board) do
      "wiki" -> ~p"/boards/#{board}/wiki"
      view -> view_mode_path(board, view)
    end
  end

  @doc "The icon for a view mode (an atom or the string stored in a saved view)."
  def mode_icon(mode) do
    {_mode, _suffix, _label, icon, _title, _key} = mode_tab(mode)
    icon
  end

  # A view mode's entry in the view switcher's list
  # (`SlipdockComponents.view_tabs_list/0`), the one table of each view's
  # path and icon (#2877). Only a mode a saved view can hold
  # (`Config.modes/0`) is looked up; anything else is swimlanes, as an
  # unknown mode always was. That includes a stored mode that isn't a
  # string at all (a saved view's `config` is any map, an imported one
  # as the archive had it), so it is never given to `to_string/1`.
  defp mode_tab(mode) do
    name = if is_binary(mode) or is_atom(mode), do: to_string(mode)
    known = if Enum.member?(Config.modes(), name), do: name, else: "swimlanes"

    Enum.find(view_tabs_list(), fn {tab, _, _, _, _, _} -> Atom.to_string(tab) == known end)
  end

  attr :name, :string, required: true
  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :icon, :string, required: true

  attr :board, :any, default: %{}

  defp axis_select(assigns) do
    ~H"""
    <label class="flex items-center gap-1.5">
      <.icon name={@icon} class="size-4 text-base-content/50" />
      <span class="own-label text-xs text-base-content/60">{@label}</span>
      <select name={@name} class="select field w-auto" title={"#{@label} axis"}>
        <option :for={{value, label} <- Config.axes(@board)} value={value} selected={value == @value}>
          {label}
        </option>
      </select>
    </label>
    """
  end

  ## Grid ------------------------------------------------------------------

  attr :board, :any, required: true
  attr :grid, :map, required: true
  attr :config, Config, required: true
  attr :collapsed, :any, required: true, doc: "MapSet of collapsed row keys"
  attr :adding, :string, default: nil, doc: "the cell (\"row:col\") with an open quick-add form"
  attr :form_key, :integer, required: true
  attr :can_write, :boolean, default: true
  attr :narrow, :boolean, default: false, doc: "stack the grid instead of laying it out"
  attr :zone, :string, default: "Etc/UTC", doc: "the reader's timezone, for a snoozed card's day"

  attr :favourites, :any,
    default: nil,
    doc: "the reader's favourites (`Slipdock.Favourites.marks/1`)"

  def swim_grid(%{narrow: true} = assigns), do: swim_stack(assigns)

  def swim_grid(assigns) do
    assigns =
      assign(assigns,
        show: Config.shown(assigns.config),
        row_headers?: assigns.config.rows != "none",
        col_headers?: assigns.config.cols != "none",
        can_add?:
          assigns.can_write and Config.movable?(assigns.config.rows) and
            Config.movable?(assigns.config.cols),
        template: grid_template(assigns.grid, assigns.config)
      )

    ~H"""
    <div id="swim-scroll" class="kanban-scroll h-full overflow-auto">
      <.view_empty
        :if={@grid.rows == [] or @grid.cols == []}
        icon="hero-table-cells"
        shown={@grid.shown}
        hidden={@grid.hidden}
        config={@config}
      >
        <:line>Nothing to show on these axes.</:line>
      </.view_empty>

      <div
        :if={@grid.rows != [] and @grid.cols != []}
        id="swim-grid"
        class="swim-grid"
        style={@template}
      >
        <%= if @col_headers? do %>
          <div
            :if={@row_headers?}
            class="sticky left-0 top-0 z-30 border-b border-r border-base-300 bg-base-100"
          >
          </div>
          <div
            :for={col <- @grid.cols}
            class={[
              "sticky top-0 z-20 flex items-center gap-2 border-b border-r border-base-300 bg-base-100 px-3 py-2",
              header_tone(col.tone)
            ]}
          >
            <span :if={col.color} class={["size-2.5 shrink-0 rounded-full", Palette.dot(col.color)]}></span>
            <span class="truncate text-sm font-semibold" title={col.label}>{col.label}</span>
            <span :if={col.tone == :current} class="badge badge-primary badge-xs">now</span>
            <span class="badge badge-ghost badge-sm ml-auto font-mono">{col.count}</span>
          </div>
        <% end %>

        <%= for {row, ri} <- Enum.with_index(@grid.rows) do %>
          <% collapsed = MapSet.member?(@collapsed, row.key) %>
          <div
            :if={@row_headers?}
            class={[
              "sticky left-0 z-10 border-b border-r border-base-300 bg-base-100",
              header_tone(row.tone)
            ]}
            style={collapsed && "grid-column: 1 / -1"}
          >
            <button
              type="button"
              class="flex w-full items-center gap-2 px-3 py-2 text-left hover:bg-base-200/60"
              phx-click="swim_toggle_row"
              phx-value-key={row.key}
              title={if collapsed, do: "Expand row", else: "Collapse row"}
            >
              <.icon
                name={if collapsed, do: "hero-chevron-right", else: "hero-chevron-down"}
                class="size-3.5 shrink-0 text-base-content/50"
              />
              <span :if={row.color} class={["size-2.5 shrink-0 rounded-full", Palette.dot(row.color)]}></span>
              <span class="truncate text-sm font-semibold" title={row.label}>{row.label}</span>
              <span :if={row.tone == :current} class="badge badge-primary badge-xs">now</span>
              <span class="badge badge-ghost badge-sm ml-auto font-mono">{row.count}</span>
            </button>
          </div>

          <%= if not collapsed do %>
            <div
              :for={{cards, ci} <- Enum.with_index(row.cells)}
              id={"swim-cell-#{ri}-#{ci}"}
              data-id={"#{ri}:#{ci}"}
              phx-hook="Sortable"
              data-group="swim"
              data-draggable=".kanban-card"
              data-event="swim_move"
              data-disabled={to_string(!@can_write)}
              class="swim-cell group/cell space-y-2 border-b border-r border-base-300/70 bg-base-200/40 p-2"
            >
              <.card
                :for={card <- cards}
                card={card}
                id={"swim-#{ri}-#{ci}-card-#{card.id}"}
                compact={@config.density == "compact"}
                show={Config.shown(@config, card.column_id)}
                handoff_label={Slipdock.Boards.Board.handoff_label(@board)}
                cover={Slipdock.Coloring.color(card, @config.color_by, @board)}
                marks={@favourites}
                zone={@zone}
              />
              <.cell_quick_add
                :if={@adding == "#{ri}:#{ci}"}
                id={"swim-add-#{ri}-#{ci}-#{@form_key}"}
                event="swim_quick_add"
                name="cell"
                value={"#{ri}:#{ci}"}
              />
              <button
                :if={@can_add? and @adding != "#{ri}:#{ci}"}
                type="button"
                class="btn btn-ghost btn-xs w-full justify-start text-base-content/50 opacity-0 transition group-hover/cell:opacity-100 focus:opacity-100 no-hover:opacity-100"
                phx-click="swim_start_add"
                phx-value-cell={"#{ri}:#{ci}"}
              >
                <.icon name="hero-plus" class="size-3.5" /> Add
              </button>
            </div>
          <% end %>
        <% end %>
      </div>
    </div>
    """
  end

  # The swimlane grid as a phone reads it: stacked, not crossed.
  #
  # A matrix wants both axes on screen at once, and a phone has room for
  # neither — a 13rem row header plus one 17rem cell is already wider than
  # the device, so the desktop grid shows you a column of labels next to a
  # column of nothing. Stacked, the two axes become nesting: each row is a
  # section you can collapse, each column a heading inside it.
  #
  # Every cell keeps its `swim-cell-<ri>-<ci>` id, its `data-id` of
  # "ri:ci", its sortable and its quick-add form, so dragging a card between
  # cells and adding one to a cell work exactly as they do on the grid.
  defp swim_stack(assigns) do
    assigns =
      assign(assigns,
        show: Config.shown(assigns.config),
        row_headers?: assigns.config.rows != "none",
        col_headers?: assigns.config.cols != "none",
        can_add?:
          assigns.can_write and Config.movable?(assigns.config.rows) and
            Config.movable?(assigns.config.cols)
      )

    ~H"""
    <div id="swim-scroll" class="kanban-scroll h-full overflow-y-auto">
      <.view_empty
        :if={@grid.rows == [] or @grid.cols == []}
        icon="hero-table-cells"
        shown={@grid.shown}
        hidden={@grid.hidden}
        config={@config}
      >
        <:line>Nothing to show on these axes.</:line>
      </.view_empty>

      <div :if={@grid.rows != [] and @grid.cols != []} id="swim-grid">
        <%= for {row, ri} <- Enum.with_index(@grid.rows) do %>
          <% collapsed = @row_headers? and MapSet.member?(@collapsed, row.key) %>
          <section class="border-b border-base-300">
            <button
              :if={@row_headers?}
              type="button"
              class={[
                "sticky top-0 z-20 flex w-full items-center gap-2 border-b border-base-300 bg-base-100 px-3 py-2 text-left",
                header_tone(row.tone)
              ]}
              phx-click="swim_toggle_row"
              phx-value-key={row.key}
              aria-expanded={to_string(!collapsed)}
            >
              <.icon
                name={if collapsed, do: "hero-chevron-right", else: "hero-chevron-down"}
                class="size-4 shrink-0 text-base-content/50"
              />
              <span :if={row.color} class={["size-2.5 shrink-0 rounded-full", Palette.dot(row.color)]}></span>
              <span class="truncate text-sm font-semibold">{row.label}</span>
              <span :if={row.tone == :current} class="badge badge-primary badge-xs">now</span>
              <span class="badge badge-ghost badge-sm ml-auto font-mono">{row.count}</span>
            </button>

            <div :if={not collapsed} class="divide-y divide-base-300/60">
              <div
                :for={{cards, ci} <- Enum.with_index(row.cells)}
                :if={cards != [] or @can_add?}
                class="bg-base-200/40 px-2 py-2"
              >
                <% col = Enum.at(@grid.cols, ci) %>
                <div
                  :if={@col_headers? and col}
                  class={["mb-1.5 flex items-center gap-1.5 px-1", header_tone(col.tone)]}
                >
                  <span
                    :if={col.color}
                    class={["size-2 shrink-0 rounded-full", Palette.dot(col.color)]}
                  ></span>
                  <span class="truncate text-2xs font-semibold uppercase tracking-wide text-base-content/60">
                    {col.label}
                  </span>
                  <span :if={col.tone == :current} class="badge badge-primary badge-xs">now</span>
                  <span class="ml-auto font-mono text-2xs text-base-content/40">{length(cards)}</span>
                </div>

                <div
                  id={"swim-cell-#{ri}-#{ci}"}
                  data-id={"#{ri}:#{ci}"}
                  phx-hook="Sortable"
                  data-group="swim"
                  data-draggable=".kanban-card"
                  data-event="swim_move"
                  data-disabled={to_string(!@can_write)}
                  class="swim-cell swim-cell-stacked space-y-2"
                >
                  <.card
                    :for={card <- cards}
                    card={card}
                    id={"swim-#{ri}-#{ci}-card-#{card.id}"}
                    compact={@config.density == "compact"}
                    show={Config.shown(@config, card.column_id)}
                    handoff_label={Slipdock.Boards.Board.handoff_label(@board)}
                    cover={Slipdock.Coloring.color(card, @config.color_by, @board)}
                    marks={@favourites}
                    zone={@zone}
                  />
                </div>

                <.cell_quick_add
                  :if={@adding == "#{ri}:#{ci}"}
                  id={"swim-add-#{ri}-#{ci}-#{@form_key}"}
                  event="swim_quick_add"
                  name="cell"
                  value={"#{ri}:#{ci}"}
                  class="mt-2"
                />
                <button
                  :if={@can_add? and @adding != "#{ri}:#{ci}"}
                  type="button"
                  class="btn btn-ghost btn-xs mt-1 w-full justify-start text-base-content/50"
                  phx-click="swim_start_add"
                  phx-value-cell={"#{ri}:#{ci}"}
                >
                  <.icon name="hero-plus" class="size-3.5" /> Add
                </button>
              </div>
            </div>
          </section>
        <% end %>
      </div>
    </div>
    """
  end

  attr :id, :string, required: true, doc: "the form's id; the title input is `<id>-input`"
  attr :event, :string, required: true, doc: "the event the form submits"
  attr :name, :string, required: true, doc: "the hidden field naming the cell"
  attr :value, :string, required: true, doc: "the cell: a swimlane's `row:col`, a calendar day"
  attr :class, :string, default: nil, doc: "its margin where it sits"

  @doc """
  The quick-add form opened in a cell (#2891): a swimlane cell or a calendar
  day, the only one. A title input (`Focus` hook, Escape sends
  `swim_cancel_add`), **Add card** and an X that sends `swim_cancel_add`, with
  the hidden `name`/`value` telling the `event` which cell it was. Put the
  id's form key in `id`, so a fresh form remounts the input and it takes focus.
  """
  def cell_quick_add(assigns) do
    ~H"""
    <form id={@id} phx-submit={@event} class={["kanban-pop space-y-2", @class]}>
      <input type="hidden" name={@name} value={@value} />
      <input
        type="text"
        name="title"
        placeholder="Card title, then Enter"
        class="input field w-full"
        phx-hook="Focus"
        id={"#{@id}-input"}
        phx-window-keydown="swim_cancel_add"
        phx-key="Escape"
        autocomplete="off"
        required
      />
      <div class="flex items-center gap-1">
        <button type="submit" class="btn btn-primary btn-xs">Add card</button>
        <button
          type="button"
          class="btn btn-ghost btn-xs btn-square"
          aria-label="Cancel"
          phx-click="swim_cancel_add"
        >
          <.icon name="hero-x-mark" class="size-3.5" />
        </button>
      </div>
    </form>
    """
  end

  defp grid_template(grid, config) do
    row_header = if config.rows != "none", do: "13rem ", else: ""
    cell = "minmax(#{cell_min(config)}, 1fr)"
    "grid-template-columns: #{row_header}repeat(#{length(grid.cols)}, #{cell});"
  end

  # The narrowest a swimlane column gets, by list width; "normal" is the
  # width it always had, a little narrower for compact cards.
  defp cell_min(%{width: "narrow"}), do: "12rem"
  defp cell_min(%{width: "wide"}), do: "22rem"
  defp cell_min(%{width: "wider"}), do: "28rem"
  defp cell_min(%{density: "compact"}), do: "15rem"
  defp cell_min(_), do: "17rem"

  defp header_tone(:current), do: "border-t-2 border-t-primary text-primary"
  defp header_tone(:past), do: "text-error/80"
  defp header_tone(_), do: nil

  defp depth_int("all"), do: 1
  defp depth_int(d), do: String.to_integer(d)
end

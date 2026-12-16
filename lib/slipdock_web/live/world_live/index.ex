defmodule SlipdockWeb.WorldLive.Index do
  @moduledoc """
  **At a glance** (#4733, `/world`): one page for the signed-in person's
  whole Slipdock world, read from `Slipdock.World` and again every 15
  seconds while it is open.

    * the numbers across the top: overdue, due today, due this week, in
      progress, flagged for a person, runners working and jobs queued;
    * **Up next**: the open cards that ask for attention, in urgency bands
      (overdue, today, this week, flagged, urgent, in progress), each a tile
      saying why it is there;
    * **Coming due**: the next 14 days as bars, with what is already overdue
      beside them, and what was finished on each of the last 14;
    * **Runners**: each machine as a tile with its load (load average over
      its CPUs, and memory in use, as the daemon reports them), its runners
      and the card each is building, in which directory; then the runners no
      machine of yours runs, and the queue;
    * **Boards**: each board's open cards as a bar of to do, in progress and
      the rest, with what was done in the last week; then the boards
      switched off the page (*Include in At a glance*, #4754), each linking
      to its settings.

  It reads only boards the person can read whole and changes nothing.
  """
  use SlipdockWeb, :live_view

  alias Slipdock.{Pulse, World}
  alias SlipdockWeb.{Dates, JobComponents}
  alias SlipdockWeb.BoardLive.JobLogComponent

  @every 15_000

  @bands [
    {:overdue, "Overdue", "hero-exclamation-triangle"},
    {:today, "Today", "hero-sun"},
    {:soon, "This week", "hero-calendar-days"},
    {:flagged, "Needs a person", "hero-hand-raised"},
    {:urgent, "Urgent", "hero-fire"},
    {:doing, "In progress", "hero-play"}
  ]

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(page_title: "At a glance", page_jumps: []) |> load()}
  end

  defp load(socket) do
    if connected?(socket), do: Process.send_after(self(), :tick, @every)
    now = DateTime.utc_now()
    assign(socket, now: now, w: World.snapshot(socket.assigns.current_user, now: now))
  end

  @impl true
  def handle_info(:tick, socket), do: {:noreply, load(socket)}

  # More of a shown job's live log arrived (#4938): its log reads the new lines.
  def handle_info({:transcript, job_id, _lines}, socket) do
    JobLogComponent.notify(job_id)
    {:noreply, socket}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  ## Helpers -------------------------------------------------------------------

  defp bands(todo) do
    for {key, label, icon} <- @bands,
        cards = Enum.filter(todo, &(&1.band == key)),
        do: %{key: key, label: label, icon: icon, cards: cards}
  end

  defp later(todo), do: Enum.filter(todo, &(&1.band == :later))

  defp band_tone(:overdue), do: "border-l-error bg-error/5"
  defp band_tone(:today), do: "border-l-warning bg-warning/5"
  defp band_tone(:soon), do: "border-l-info bg-info/5"
  defp band_tone(:flagged), do: "border-l-secondary bg-secondary/5"
  defp band_tone(:urgent), do: "border-l-error/60 bg-error/5"
  defp band_tone(:doing), do: "border-l-primary bg-primary/5"
  defp band_tone(_), do: "border-l-base-content/20"

  defp band_text(:overdue), do: "text-error"
  defp band_text(:today), do: "text-warning"
  defp band_text(:soon), do: "text-info"
  defp band_text(:flagged), do: "text-secondary"
  defp band_text(:urgent), do: "text-error"
  defp band_text(:doing), do: "text-primary"
  defp band_text(_), do: "text-base-content/60"

  defp priority_dot("critical"), do: "bg-error"
  defp priority_dot("high"), do: "bg-warning"
  defp priority_dot("medium"), do: "bg-info"
  defp priority_dot("low"), do: "bg-base-content/30"
  defp priority_dot(_), do: nil

  defp since(nil, _now), do: nil
  defp since(%DateTime{} = at, now), do: Pulse.duration(max(DateTime.diff(now, at), 0))

  defp working(w),
    do:
      w.machines
      |> Enum.flat_map(& &1.runners)
      |> Enum.concat(w.elsewhere)
      |> Enum.count(&(&1.jobs != []))

  defp runner_total(w),
    do: w.machines |> Enum.flat_map(& &1.runners) |> Enum.concat(w.elsewhere) |> length()

  # A gauge's colour: calm, busy, then hot.
  defp heat(nil), do: "text-base-content/30"
  defp heat(pct) when pct < 60, do: "text-success"
  defp heat(pct) when pct < 90, do: "text-warning"
  defp heat(_), do: "text-error"

  defp heat_bg(pct) when pct < 60, do: "bg-success"
  defp heat_bg(pct) when pct < 90, do: "bg-warning"
  defp heat_bg(_), do: "bg-error"

  # The ring's dash for a percentage (the ring's circumference is 100).
  defp dash(nil), do: "0 100"
  defp dash(pct), do: "#{min(pct, 100)} 100"

  defp scale(days), do: max(Enum.max(Enum.map(days, & &1.count), fn -> 0 end), 1)

  defp bar_height(count, max), do: if(count == 0, do: 0, else: max(round(count / max * 100), 6))

  defp board_total(b), do: b.todo + b.doing + b.other

  # Every board's bar on one scale, so a big board reads big.
  defp biggest(boards), do: boards |> Enum.map(&board_total/1) |> Enum.max(fn -> 0 end) |> max(1)

  defp short_dir(dir) do
    case Path.split(dir) do
      parts when length(parts) > 3 -> "…/" <> Path.join(Enum.take(parts, -2))
      _ -> dir
    end
  end

  defp gb(nil), do: nil
  defp gb(mb), do: "#{Float.round(mb / 1024, 1)} GB"

  ## Components ----------------------------------------------------------------

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :value, :any, required: true
  attr :icon, :string, required: true
  attr :tone, :string, default: "text-base-content"
  attr :hot, :boolean, default: false

  defp stat(assigns) do
    ~H"""
    <div
      id={@id}
      class={[
        "flex items-center gap-3 rounded-2xl bg-base-100 p-3 shadow-sm ring-1 ring-base-content/10",
        @hot && "ring-2 ring-error/40"
      ]}
    >
      <div class={["grid size-10 shrink-0 place-items-center rounded-xl bg-base-200", @tone]}>
        <.icon name={@icon} class="size-5" />
      </div>
      <div class="min-w-0">
        <div class={["text-2xl font-bold leading-none tabular-nums", @tone]}>{@value}</div>
        <div class="mt-1 truncate text-xs text-base-content/60">{@label}</div>
      </div>
    </div>
    """
  end

  attr :card, :map, required: true

  defp tile(assigns) do
    ~H"""
    <.link
      id={"world-card-#{@card.id}"}
      navigate={~p"/boards/#{@card.board_id}/cards/#{@card.id}"}
      class={[
        "block rounded-xl border-l-4 bg-base-100 p-2.5 shadow-sm ring-1 ring-base-content/5 transition-transform hover:-translate-y-0.5 hover:shadow-md",
        band_tone(@card.band)
      ]}
    >
      <div class="flex items-start gap-2">
        <span
          :if={priority_dot(@card.priority)}
          class={["mt-1.5 size-2 shrink-0 rounded-full", priority_dot(@card.priority)]}
          title={"#{@card.priority} priority"}
        ></span>
        <span class="line-clamp-2 text-sm font-medium leading-snug">{@card.title}</span>
      </div>
      <div class="mt-1.5 flex flex-wrap items-center gap-1 text-2xs">
        <span class="rounded bg-base-200 px-1.5 py-0.5 text-base-content/70">{@card.board}</span>
        <span class="text-base-content/50">{@card.list}</span>
        <span
          :for={why <- Enum.take(@card.why, 2)}
          class={["rounded-full px-1.5 py-0.5 font-medium", band_text(@card.band), "bg-base-200/70"]}
        >
          {why}
        </span>
      </div>
    </.link>
    """
  end

  attr :machine, :map, required: true
  attr :now, :any, required: true

  defp machine_tile(assigns) do
    assigns = assign(assigns, v: assigns.machine.vitals)

    ~H"""
    <article
      id={"world-machine-#{@machine.id}"}
      class="space-y-3 rounded-2xl bg-base-100 p-4 shadow-sm ring-1 ring-base-content/10"
    >
      <header class="flex items-center gap-3">
        <div class="relative size-16 shrink-0" title="Load average over its CPUs">
          <svg viewBox="0 0 36 36" class="size-16 -rotate-90">
            <circle cx="18" cy="18" r="15.915" fill="none" class="stroke-base-200" stroke-width="3.5" />
            <circle
              cx="18"
              cy="18"
              r="15.915"
              fill="none"
              stroke="currentColor"
              stroke-width="3.5"
              stroke-linecap="round"
              stroke-dasharray={dash(@v && @v.load_pct)}
              class={heat(@v && @v.load_pct)}
            />
          </svg>
          <div class="absolute inset-0 grid place-items-center text-center leading-none">
            <span :if={@v && @v.load_pct} class="text-sm font-bold tabular-nums">
              {@v.load_pct}%
            </span>
            <span :if={!(@v && @v.load_pct)} class="text-xs text-base-content/40">–</span>
          </div>
        </div>
        <div class="min-w-0 flex-1">
          <div class="flex items-center gap-2">
            <span class={[
              "size-2.5 shrink-0 rounded-full",
              if(@machine.online, do: "bg-success animate-pulse", else: "bg-base-content/30")
            ]}></span>
            <.link
              navigate={~p"/machines/#{@machine.id}"}
              class="truncate font-semibold hover:underline"
            >
              {@machine.name}
            </.link>
          </div>
          <p class="truncate text-xs text-base-content/60">
            {@machine.hostname} · {@machine.os} · {if @machine.online, do: "online", else: "offline"}
          </p>
          <p :if={@v} class="text-xs text-base-content/60">
            load {@v.load} on {@v.cpus} CPUs
          </p>
          <p :if={!@v} class="text-xs text-base-content/40">
            No load reported yet
          </p>
          <div :if={@v && @v.mem_pct} class="mt-1 flex items-center gap-2" title="Memory in use">
            <div class="h-1.5 flex-1 overflow-hidden rounded-full bg-base-200">
              <div
                class={["h-full rounded-full", heat_bg(@v.mem_pct)]}
                style={"width: #{@v.mem_pct}%"}
              >
              </div>
            </div>
            <span class="shrink-0 text-2xs tabular-nums text-base-content/60">
              mem {@v.mem_pct}% of {gb(@v.mem_total_mb)}
            </span>
          </div>
        </div>
      </header>
      <ul class="space-y-1.5">
        <li :if={@machine.runners == []} class="text-xs text-base-content/50">No runners on it.</li>
        <li :for={r <- @machine.runners}>
          <.runner_row runner={r} now={@now} />
        </li>
      </ul>
    </article>
    """
  end

  attr :runner, :map, required: true
  attr :now, :any, required: true

  defp runner_row(assigns) do
    ~H"""
    <div
      id={"world-runner-#{@runner.id}"}
      class={[
        "rounded-lg px-2 py-1.5 text-sm",
        if(@runner.jobs != [], do: "bg-primary/10 ring-1 ring-primary/30", else: "bg-base-200/50")
      ]}
    >
      <div class="flex flex-wrap items-center gap-x-2 text-xs">
        <span class={[
          "size-2 rounded-full",
          cond do
            @runner.jobs != [] -> "bg-primary animate-pulse"
            @runner.paused -> "bg-warning"
            @runner.online -> "bg-success"
            true -> "bg-base-content/30"
          end
        ]}></span>
        <span class="font-medium">{@runner.name}</span>
        <span class="text-base-content/60">
          {@runner.board} · pool {@runner.pool}{if @runner.paused, do: " · paused"}{if @runner.session,
            do: " · Claude session"}
        </span>
        <span
          :if={@runner.directory}
          class="ml-auto truncate font-mono text-2xs text-base-content/50"
          title={@runner.directory}
        >
          {short_dir(@runner.directory)}
        </span>
      </div>
      <div :for={j <- @runner.jobs} class="mt-1 space-y-0.5">
        <div class="flex items-center gap-2">
          <span class="badge badge-primary badge-xs">{j.kind}</span>
          <JobComponents.job_subject
            job={j}
            class="min-w-0 truncate font-medium"
            link_class="hover:underline"
          >
            {j.card}
          </JobComponents.job_subject>
          <span class="ml-auto shrink-0 text-2xs text-base-content/60">{since(j.since, @now)}</span>
        </div>
        <p :if={j.step} class="truncate text-2xs text-base-content/60" title={j.step}>{j.step}</p>
        <%!-- Its live log, folded until asked (#4938). --%>
        <.live_component
          module={JobLogComponent}
          id={JobLogComponent.id("world", j.id)}
          job={j.record}
          folded
        />
      </div>
    </div>
    """
  end

  ## Page ----------------------------------------------------------------------

  @impl true
  def render(assigns) do
    assigns = assign(assigns, bands: bands(assigns.w.todo), later: later(assigns.w.todo))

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
      nav_active={:world}
      page_jumps={@page_jumps}
    >
      <div id="world-shell" class="kanban-scroll h-full overflow-y-auto">
        <.page width="full" class="space-y-6">
          <.page_header id="world-title" title="At a glance">
            <:meta>
              What you have to do, what your runners are building, and how loaded their machines are, across every board.
              <span class="mt-1 block text-xs">
                As of <span id="world-at">{Dates.time(@now)}</span>, read again every 15 seconds.
              </span>
            </:meta>
          </.page_header>

          <section id="world-stats" class="grid grid-cols-2 gap-3 sm:grid-cols-4 xl:grid-cols-7">
            <.stat
              id="world-stat-overdue"
              label="Overdue"
              value={@w.counts.overdue}
              icon="hero-exclamation-triangle"
              tone={if @w.counts.overdue > 0, do: "text-error", else: "text-base-content/40"}
              hot={@w.counts.overdue > 0}
            />
            <.stat
              id="world-stat-today"
              label="Due today"
              value={@w.counts.today}
              icon="hero-sun"
              tone="text-warning"
            />
            <.stat
              id="world-stat-week"
              label="Due within 7 days"
              value={@w.counts.week}
              icon="hero-calendar-days"
              tone="text-info"
            />
            <.stat
              id="world-stat-doing"
              label="In progress"
              value={@w.counts.doing}
              icon="hero-play"
              tone="text-primary"
            />
            <.stat
              id="world-stat-flagged"
              label="Flagged for a person"
              value={@w.counts.flagged}
              icon="hero-hand-raised"
              tone="text-secondary"
            />
            <.stat
              id="world-stat-runners"
              label="Runners working"
              value={"#{working(@w)}/#{runner_total(@w)}"}
              icon="hero-cpu-chip"
              tone="text-primary"
            />
            <.stat
              id="world-stat-queue"
              label="Jobs queued"
              value={length(@w.queued)}
              icon="hero-queue-list"
              tone={if @w.queued != [], do: "text-warning", else: "text-base-content/40"}
            />
          </section>

          <div class="grid gap-6 xl:grid-cols-5">
            <section id="world-todo" class="space-y-3 xl:col-span-3">
              <h2 class="section-title">
                Up next <span class="badge badge-ghost badge-sm">{@w.counts.open} open cards</span>
              </h2>
              <.empty_state
                :if={@w.todo == []}
                id="world-todo-empty"
                compact
                icon="hero-check-badge"
                title="Nothing pressing"
              >
                No open card is overdue, due soon, flagged, urgent or in progress.
              </.empty_state>
              <div class="grid gap-3 md:grid-cols-2 2xl:grid-cols-3">
                <div :for={b <- @bands} id={"world-band-#{b.key}"} class="space-y-2">
                  <h3 class={[
                    "flex items-center gap-1.5 text-xs font-semibold uppercase tracking-wide",
                    band_text(b.key)
                  ]}>
                    <.icon name={b.icon} class="size-4" /> {b.label}
                    <span class="rounded-full bg-base-200 px-1.5 text-base-content/70">{length(
                      b.cards
                    )}</span>
                  </h3>
                  <.tile :for={c <- Enum.take(b.cards, 8)} card={c} />
                  <p :if={length(b.cards) > 8} class="text-2xs text-base-content/50">
                    and {length(b.cards) - 8} more
                  </p>
                </div>
              </div>
              <details :if={@later != []} id="world-later" class="text-sm">
                <summary class="cursor-pointer text-xs text-base-content/60">
                  {length(@later)} more with a date or priority further off
                </summary>
                <div class="mt-2 grid gap-2 md:grid-cols-2 2xl:grid-cols-3">
                  <.tile :for={c <- @later} card={c} />
                </div>
              </details>
            </section>

            <section id="world-due" class="space-y-3 xl:col-span-2">
              <h2 class="section-title">Coming due</h2>
              <div class="rounded-2xl bg-base-100 p-4 shadow-sm ring-1 ring-base-content/10">
                <div class="flex h-36 items-end gap-1">
                  <div
                    id="world-due-overdue"
                    class="flex h-full w-8 shrink-0 flex-col items-center justify-end gap-1"
                    title={"#{@w.due.overdue} overdue"}
                  >
                    <span class="text-2xs font-semibold tabular-nums text-error">{@w.due.overdue}</span>
                    <div
                      class="w-full rounded-t bg-error"
                      style={"height: #{bar_height(@w.due.overdue, max(scale(@w.due.days), @w.due.overdue))}%"}
                    >
                    </div>
                  </div>
                  <div class="mx-1 h-full w-px bg-base-300"></div>
                  <div
                    :for={d <- @w.due.days}
                    id={"world-due-#{d.date}"}
                    class="flex h-full min-w-0 flex-1 flex-col items-center justify-end gap-1"
                    title={"#{d.count} due #{Dates.weekday(d.date)}"}
                  >
                    <span :if={d.count > 0} class="text-2xs tabular-nums text-base-content/70">{d.count}</span>
                    <div
                      class={[
                        "w-full rounded-t",
                        if(d.date == @w.today, do: "bg-warning", else: "bg-info/70")
                      ]}
                      style={"height: #{bar_height(d.count, max(scale(@w.due.days), @w.due.overdue))}%"}
                    >
                    </div>
                  </div>
                </div>
                <div class="mt-1 flex gap-1 text-2xs text-base-content/50">
                  <span class="w-8 shrink-0 text-center">late</span>
                  <span class="mx-1 w-px"></span>
                  <span
                    :for={d <- @w.due.days}
                    class={[
                      "min-w-0 flex-1 text-center",
                      d.date == @w.today && "font-bold text-warning"
                    ]}
                  >
                    {d.date |> Dates.day_name() |> String.first()}<br />{d.date.day}
                  </span>
                </div>
              </div>

              <h2 class="section-title">Finished, last 14 days</h2>
              <div
                id="world-done"
                class="flex h-20 items-end gap-1 rounded-2xl bg-base-100 p-3 shadow-sm ring-1 ring-base-content/10"
              >
                <div
                  :for={d <- @w.done_days}
                  class="flex h-full min-w-0 flex-1 flex-col justify-end"
                  title={"#{d.count} finished #{Dates.weekday(d.date)}"}
                >
                  <div
                    class="w-full rounded-t bg-success/80"
                    style={"height: #{bar_height(d.count, scale(@w.done_days))}%"}
                  >
                  </div>
                </div>
              </div>
              <p class="text-xs text-base-content/60">
                {Enum.sum(Enum.map(@w.done_days, & &1.count))} cards finished · runner jobs in the last day:
                <span id="world-jobs-24h">
                  {Map.get(@w.jobs_24h, "done", 0)} done, {Map.get(@w.jobs_24h, "failed", 0) +
                    Map.get(@w.jobs_24h, "timeout", 0)} failed
                </span>
              </p>
            </section>
          </div>

          <section id="world-runners" class="space-y-3">
            <h2 class="section-title">
              Runners
              <span class="badge badge-ghost badge-sm">
                {working(@w)} working · {length(@w.machines)} {if length(@w.machines) == 1,
                  do: "machine",
                  else: "machines"}
              </span>
            </h2>
            <.empty_state
              :if={@w.machines == [] and @w.elsewhere == []}
              id="world-no-machines"
              compact
              icon="hero-cpu-chip"
              title="No machines"
            >
              No machine of yours runs the runner daemon yet.
              <:action>
                <.link navigate={~p"/account/machines"} class="btn btn-sm">Add one</.link>
              </:action>
            </.empty_state>
            <div class="grid gap-4 md:grid-cols-2 2xl:grid-cols-3">
              <.machine_tile :for={m <- @w.machines} machine={m} now={@now} />
              <article
                :if={@w.elsewhere != []}
                id="world-elsewhere"
                class="space-y-2 rounded-2xl bg-base-100 p-4 shadow-sm ring-1 ring-base-content/10"
              >
                <h3 class="flex items-center gap-2 font-semibold">
                  <.icon name="hero-cloud" class="size-5 text-base-content/60" /> Elsewhere
                </h3>
                <p class="text-xs text-base-content/60">
                  Runners on your boards that no machine of yours runs: Claude sessions, other people's machines, scripts.
                </p>
                <.runner_row :for={r <- @w.elsewhere} runner={r} now={@now} />
              </article>
            </div>

            <div :if={@w.queued != []} id="world-queue" class="space-y-2">
              <h3 class="text-xs font-semibold uppercase tracking-wide text-warning">
                Queue · {length(@w.queued)}
              </h3>
              <div class="flex gap-2 overflow-x-auto pb-1">
                <div
                  :for={j <- @w.queued}
                  id={"world-queued-#{j.id}"}
                  class="w-56 shrink-0 rounded-xl bg-base-100 p-2.5 text-xs shadow-sm ring-1 ring-warning/30"
                >
                  <div class="flex items-center gap-1.5">
                    <span class="badge badge-warning badge-xs">{j.kind}</span>
                    <span class="text-base-content/60">{j.board} · {since(j.since, @now)}</span>
                  </div>
                  <JobComponents.job_subject
                    job={j}
                    class="mt-1 line-clamp-2 block font-medium"
                    link_class="hover:underline"
                  >
                    {j.card}
                  </JobComponents.job_subject>
                  <p :if={j.held} class="mt-1 line-clamp-2 text-base-content/60" title={j.held}>
                    {j.held}
                  </p>
                </div>
              </div>
            </div>
          </section>

          <section id="world-boards" class="space-y-3">
            <h2 class="section-title">Boards</h2>
            <div class="flex flex-wrap gap-3 text-2xs text-base-content/60">
              <span class="flex items-center gap-1"><span class="size-2 rounded-sm bg-primary"></span>in progress</span>
              <span class="flex items-center gap-1"><span class="size-2 rounded-sm bg-info/60"></span>to do</span>
              <span class="flex items-center gap-1"><span class="size-2 rounded-sm bg-base-content/20"></span>other lists</span>
              <span class="flex items-center gap-1"><span class="size-2 rounded-sm bg-success"></span>done in 7 days</span>
            </div>
            <div class="grid gap-x-6 gap-y-2 rounded-2xl bg-base-100 p-4 shadow-sm ring-1 ring-base-content/10 lg:grid-cols-2">
              <div
                :for={b <- @w.boards}
                id={"world-board-#{b.id}"}
                class="flex items-center gap-3 text-sm"
              >
                <.link
                  navigate={~p"/boards/#{b.id}"}
                  class="w-40 shrink-0 truncate font-medium hover:underline"
                >
                  {b.name}
                </.link>
                <div
                  class="flex h-3 flex-1 overflow-hidden rounded-full bg-base-200/60"
                  title={"#{b.doing} in progress · #{b.todo} to do · #{b.other} in other lists"}
                >
                  <div
                    :for={
                      {n, cls} <- [
                        {b.doing, "bg-primary"},
                        {b.todo, "bg-info/60"},
                        {b.other, "bg-base-content/20"}
                      ]
                    }
                    :if={n > 0}
                    class={cls}
                    style={"width: #{n / biggest(@w.boards) * 100}%"}
                  >
                  </div>
                </div>
                <span class="w-10 shrink-0 text-right text-xs tabular-nums text-base-content/60">{board_total(
                  b
                )}</span>
                <span
                  class="w-12 shrink-0 text-right text-xs tabular-nums text-success"
                  title="Done in the last 7 days"
                >
                  +{b.done_7d}
                </span>
              </div>
            </div>
            <%!-- Boards switched off this page in their settings (#4754). --%>
            <p :if={@w.left_off != []} id="world-left-off" class="text-xs text-base-content/60">
              Left off this page ({length(@w.left_off)}): <span :for={
                {b, i} <- Enum.with_index(@w.left_off)
              }>
                <.link
                  navigate={~p"/boards/#{b.id}/settings?tab=features"}
                  id={"world-left-off-#{b.id}"}
                  class="link link-hover"
                >{b.name}</.link>{if i < length(@w.left_off) - 1, do: ","}
              </span>. Turn
              <em>Include in At a glance</em> on in a board's settings to bring it back.
            </p>
          </section>
        </.page>
      </div>
    </Layouts.app>
    """
  end
end

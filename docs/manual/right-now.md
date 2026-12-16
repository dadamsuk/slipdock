[Slipdock — the manual](../manual.md)

## Right now

What is happening on a board's tree at this moment, on one page: the board's
**Right now** page (`/boards/:id/now`). On a board with
[Agentic Building](the-header-and-the-avatar-menu.md#agentic-building) on it is one click from the board page:
the pulse line (*2 in progress · 1 waiting · …*) opens it, and with the pulse
off a line of its own says what is on (*1 runner working · 2 cards in
progress · 1 queued*) and opens it. The delivery line under it (the rocket)
opens the long-term numbers, the Visualise view, once there are deploys.
The Agentic Building page has a
*Right now* tile too: the runners working, with the cards in progress and the
jobs queued under it.

The page covers the board's whole tree (its root and every sub-board, since
runners take work from all of it), read again every few seconds:

- **Runners**: each one at work, online or not, and the jobs it holds now,
  with the card, how long since it was claimed and the latest step its agent
  reported.
- **In progress**: every open card in an in-progress list (a list with the
  *In progress* category, or with no category and a name that says so, like
  the Simple template's *Doing*),
  and every card a runner is building (a claimed or running job other than
  a verify, merge, overseer or probe job), wherever it sits, so a card whose agent never moved it
  still shows, marked *Not in a doing list* (`in_doing: false` in the API and
  MCP, *(not a doing list)* after its list in `slipdock now`). Longest there
  first, with where it sits (the board and list, and the epic
  whose sub-board holds it), its state line (*Building · Mac Studio · 7m*,
  *Waiting on Dana*), the runner loop holding it, and what holds it: waiting
  on a person, verifying, merging, blocked, in review, *Rework, no job*
  (red: an epic whose rejected subcard has no job on it or the epic, with a
  line under it naming the subcard; `rework_stalled` and `why` in the API,
  and a line under the table in `slipdock now`) or stuck (red: the health
  monitor's flag, an incident for a person). A card held by none of
  those but longer in its list than usual says so in amber, *Past usual
  stay*, as its tile's age chip does.
- **Queued**: the jobs waiting for a runner, oldest first, each with its pool
  and why it is held, if something holds it (a pause, a full WIP limit, no
  runner online).
- **Idle runners**, at the bottom of the page: the runners holding no job,
  online or not, so the working ones lead it. A runner that takes a job moves
  up into **Runners** the next time the page is read.

Anyone who can read the board and its tree's root board can look; it changes
nothing. The same snapshot from the CLI, the API and MCP:

```
slipdock now <board>           the counts, then each runner at work with its jobs'
                               steps, the cards in progress (where each sits, its
                               state, what holds it, the runner on it, how long),
                               the queue and, last, the idle runners
slipdock now <board> --json    the API's JSON, as it is
GET /api/boards/:board/now     runners (each with its jobs), in_progress, queued, counts
```

MCP: `get_board` with `now: true`.

## At a glance

**At a glance** (`/world`, in the header beside *My work*, and *At a glance*
in the command palette) is one page for your whole Slipdock world, across
every board you can read whole (not one you have muted, nor one you see only
through a saved view, nor one switched off the page: see below), read again
every 15 seconds:

- **The numbers across the top**: cards overdue, due today, due within 7
  days, in progress and flagged for a person; runners working out of all of
  yours; and jobs queued.
- **Up next**: the open cards that ask for attention, in bands: *Overdue*,
  *Today*, *This week*, *Needs a person* (flagged `waiting`, `flagged`,
  `stuck` or `blocked`), *Urgent* (critical or high priority) and *In
  progress*. Each card scores for its due date, its priority, those flags
  (`review` a little less), being in a doing list and being assigned to you;
  the most urgent come first, each tile saying why it is there. A card that
  scores nothing, a plain backlog card, is left off; cards further off sit
  under a closed line at the foot.
- **Coming due**: the next 14 days as bars, with what is already late beside
  them, and under it what was finished on each of the last 14 days and the
  runner jobs that finished in the last day.
- **Runners**: each of your machines as a tile with a ring for its load (the
  load average over its CPUs; amber from 60%, red from 90%) and a bar for
  memory in use, as its daemon reports them with each config ask (see
  [Machines](machines.md)); then its runners, each with its board, pool and
  working directory, and the card its job is building with the latest step
  and how long. Under each job, its **live log** is folded under *Live log*
  (with how many lines it has so far); click it to read it there, updating
  as the runner sends more, and again to fold it. Each opens on its own. Runners on your boards that no machine of yours runs (Claude
  sessions, someone else's machine) are under *Elsewhere* while online or
  working, and the queue follows, each job with why it is held.
- **Boards**: each board's open cards as one bar (in progress, to do, other
  lists), on one scale so a big board reads big, with what was done in the
  last 7 days.

**Leaving a board off.** A demo, test or experimental board can be kept off
the page for everyone: turn off **Include in At a glance** in the board's
settings (*Features*), or `slipdock set-board <board> --no-in-glance`,
`PATCH /api/boards/:board` with `"in_glance": false`, or MCP `update_board`
`in_glance: false`. It is on for every board until someone turns it off. A
board switched off takes the boards under it with it: their cards, due
dates, finished counts, bars and runner jobs all stay off. The foot of the
page names the boards left off, each linking to its settings to bring it
back.

It changes nothing. The same numbers are in the API already: a board's
`now`, `GET /api/work` and `GET /api/machines/:id` (with `vitals`).

---

← [The health monitor](the-health-monitor.md) · [Contents](../manual.md) · [The overseer](the-overseer.md) →

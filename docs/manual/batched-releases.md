[Slipdock — the manual](../manual.md)

## Batched releases

Merging and releasing are separate. A board tree's **release mode** says
how merged work reaches production: `on_merge`, where each merge deploys
(the default), or `batched`, where merges wait for a release. With it goes
an **age cap** in hours: how long the oldest waiting merge may wait before
it triggers a release (blank is off).

Both belong to the tree, so they are set on its root board: the Agentic
Building page's *Releases* section, `slipdock set-board <board>
--release-mode batched --release-age-cap 24` (`on-merge`, and `off` for
the cap, put them back), `PATCH /api/boards/:board {"release_mode":
"batched", "release_age_cap_hours": 24}` or MCP `update_board`. A
sub-board shows its root's, read-only, and refuses its own with a message
naming the root. Every board's JSON reads the tree's back
(`release_mode`, `release_age_cap_hours`), `list_boards` gives a batched
tree's as `release`, and a portable export carries them.

**Why batch.** One card, one release costs a post-merge suite, an image
build and a deploy for every card, which on a private repository is paid
CI minutes each time. Batching the merges instead would keep branches
open longer and bring conflicts back, so merging stays as it
is ([Shipping by pull request](verified-work.md#shipping-by-pull-request)):
a card is verified, accepted and merged straight away, and only the
release waits.

**A card is done when it merges.** Batched changes nothing about when a
card is done. A card still completes when it merges, and what depends on
it unblocks then: an agent's work on it is over, and it never waits for
the release or fires one. Releasing is the board's: a trigger below, and
*Release now* is how a person ships. What batched adds is the card's **release
state**, worked out when the card is read:

- *Merged 1a2b3c4, awaiting release · since 12 Nov 10:04*: it has merged
  and no succeeded deploy names it yet;
- *Released to production · 12 Nov 14:32*: a succeeded
  [deploy](delivery-metrics-deploys-and-dora.md) names it.

It is on the card's panel, the *Release* line of `slipdock card`, and
`release` in the card's JSON and `get_card` (`state` `awaiting` or
`released`, `sha`, `merged_at`, and once released `environment`,
`deployment_id` and `at`, with the line above as `text`). A board that
releases on merge, and a card that hasn't merged, have none.

**What starts a release.** On a batched board a release is asked for, and
four things ask:

- a card of priority `critical` merges;
- a card marked **Release when done** merges: the card's *Release · When
  done* checkbox (shown on a batched board), `slipdock add`/`edit
  --release-when-done` (`--no-release-when-done` clears it),
  `release_when_done: true` over REST, or MCP `create_card`/`update_card`.
  Mark the one card that has to go out now, without raising its priority.
  Like a critical merge it takes the whole batch waiting; a card accepted
  with no code merged nothing, so it asks for nothing;
- **Release now**: the button on the board's release banner and on the
  Agentic Building page, `slipdock release <board>`, `POST
  /api/boards/:board/release` or MCP `release_now`. It is the board
  owner's, as pausing is;
- the age cap: the oldest card awaiting release has waited
  `release_age_cap_hours`.

Releases run one at a time. A trigger that arrives while one is running
queues a single follow-up, and further triggers join that follow-up
rather than queueing more. The answer says which happened (`how`:
`started`, `queued` or `joined`). A critical release takes whatever else
has merged since the last one: each of those cards passed its own checks,
and the release tests the combined tip.

**Who fires it.** A request queues a [runner](runners.md) job of kind
`release`, with no card, for the pool that merges. Its prompt is the
board's **release command**: one line, set on the root board (the Agentic
Building page, `slipdock set-board <board> --release-command "…"`,
`release_command` over the API and MCP), by default `gh workflow run
release.yml --ref {default_branch}`, where the runner puts the
repository's default branch in. The runner daemon runs that `gh workflow
run` form itself; any other command runs only if the machine's own
`local.json` lists it, word for word, under `release_commands`, and is
refused otherwise, since the daemon never runs what the server sends (see
[Machines](machines.md)). WIP limits never hold a release
job, and it goes only to a runner that says it takes `release`. The
server holds no credentials for your repository.

**Your release workflow.** On a batched board the release workflow is
what the release command starts, so it has to run on `workflow_dispatch`,
and a push to the default branch should deploy nothing. Slipdock's own
`release.yml` is the worked example (#2837): with the repository variable
`RELEASE_MODE` set to `batched`, a push to `main` runs none of its jobs and
takes no place in its one-at-a-time queue; a dispatch of `main` runs the
suite once on the tip, builds the image and deploys it, and a failed one
is recorded as a push's would be. Unset the variable to go back to a
release with each merge.

**Following it.** Once the job has fired the release, the request keeps
the run it started (the run the daemon names, else the first link in the
job's output). While the release runs, the board's release banner and the
Agentic Building page link it, *follow the build*, so its progress is one
click away; `slipdock releases <board>`, `GET /api/boards/:board/release`
and MCP `release_now` with `check` give it as `run_url`.

**How it ends.** The request is `released` when a succeeded deploy of the
tree is recorded, `failed` when the job or the deploy fails, and
`timed_out` when nothing is heard for 3 hours; then the follow-up starts.
On a board with delivery metrics off no deploy is ever recorded, so the
finished job is the release, and the cards it covered show *Released*
with its time. After a failed or timed-out release the age cap counts
from that release's end instead of the oldest merge, so it doesn't try
again the minute one fails.

**A red release files its fix card and holds nothing** (#3179): *Release
now* and the age cap still release, with a warning that names the failing
run. When a release's suite, build or deploy fails (a failed deploy recorded on the
tree, `slipdock deploy failed --stage S`), the deploy is recorded as
failed, the release banner says *Last release failed* with the stage and
a link to the failing run, and Slipdock files one card of priority
`critical` on top of the root board's ready list, naming the batch's
cards and linking the run. Nothing is refused: *Release now*, the age
cap, a queued follow-up, a critical merge and a *Release when done* merge all still release, each
with a warning that names the failing run (in the confirm, the flash,
the answer's `warning` over the API and MCP, the CLI's output and the
board's activity). When the fix card merges, the failure clears and its
critical trigger releases. When the cause was outside the repository and
the fix card is accepted with no code (`slipdock done <card> --no-code`),
nothing is released and it leaves the warning standing until a release
deploys past it: nothing was deployed, so production is no less stuck
until the fix is applied where it lives and a release goes out. The batch
goes at the next trigger (*Release now*, a critical merge, a *Release when
done* merge or the age cap), and the fix card says so. A deploy that succeeds to the failed
environment at the failed sha, or with it among its commits (the failed
run rerun, or a later release), clears it too, and the board's activity
says so: the fix card is archived if nothing has started on it (it is
still in the ready list with no job), and otherwise gets a comment and is
left open. A second red release while one stands files no second card,
and the board's activity says when its fix card is done already. A
release job that failed to fire, a backfilled deploy and a board that
releases on merge file no fix card.

**What the next release takes.** The release banner on every board of a
batched tree, and the *Releases* status on the Agentic Building page, say
*2 merged, awaiting release*; click it to list those cards, each a link to
the card. That list is the batch the next release ships. Once a release
starts, the line says *A release is running (2 cards)* instead, and that
opens the list of the cards it is shipping, so the batch stays in view
until the deploy has shipped it.

`slipdock releases <board>` (`GET /api/boards/:board/release`,
`release_now` with `check: true`) shows the release running, the one
queued, the last that ended and the cards awaiting release. The status is
the whole tree's, so asking it of a sub-board needs read on the root board
too. Every step is a line in the root board's activity, naming who or what
asked and the cards covered.

**Merged, not shipped.** On a board with
[delivery metrics](delivery-metrics-deploys-and-dora.md) on, a merged card
no succeeded deploy names raises a warning alert and shows *Not shipped*
after the board's *Not shipped after* minutes (20). On a board that
releases on merge those minutes count from the merge. On a batched board
they count from the card's release, not its merge: from the start of the
latest release that covered it, whatever became of that release. So a card that is only
awaiting release is never *not shipped*, however long it waits (the age
cap is what bounds that wait), and one whose release started and brought
no deploy is: *Merged 1a634c6 · not shipped 45m after its release
started*, with `release_requested_at` beside `merged_at` in the card's
`not_shipped`. The alert says when the release started, and clears when a
succeeded deploy names the card.

---

← [Verified work](verified-work.md) · [Contents](../manual.md) · [Profiles](profiles.md) →

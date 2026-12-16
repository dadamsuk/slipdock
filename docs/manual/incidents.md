[Slipdock — the manual](../manual.md)

## Incidents

What broke after it shipped, and which check should have caught it, is the
measure of whether the checks are getting better. A card says it is an
**incident** with two optional fields, set by a person (or an agent told to):

- **Caused by**: the card whose shipping caused it, on any board you can read.
- **Missed by**: the check that should have caught it: `bar` (the card's bar
  left it out), `rules` (no handbook rule covered it), `ci`, `verify` (the
  verifier passed it), `audit`, or `none` (no check could have).

Set them on the card's **Incident** line, under Dependencies: type the
causing card's number (`#123` or `123`), pick the check, **Save**; **Clear**
takes both off. The incident shows *Caused by #123 …* with a *missed by …*
badge, and the causing card lists each incident it caused (*Caused incident
#456 …*). A card you can't read can't be named, and is refused in the same
words as one that isn't there; an incident whose cause somebody else named
shows only its number to a reader who can't see it, and the cause lists only
the incidents its reader can.

While an incident names both, the causing card carries one `process` finding
with source `incident`: "#456 (incident) was missed by ci". Changing the
check (or the cause) changes that finding rather than adding another;
clearing either takes it away, unless a person has already promoted or
dismissed it. So the [Findings](findings.md) page and `slipdock findings
<board> --source incident` list them, and the card's chat reads them with its
other findings. Nothing is automatic and there is no dashboard: at a small
team's scale incidents are a list.

```sh
slipdock edit 456 --caused-by 123 --missed-by ci   # also on add; --no-caused-by, --no-missed-by
```

```
PATCH /api/cards/:id {"caused_by": 123, "missed_by": "ci"}   (null clears; also on create)
update_card / create_card  caused_by, missed_by
```

`GET /api/cards/:id` (and `get_card`) carries `caused_by` and `missed_by`,
`caused_by_card` (the cause, or `{id, hidden: true}`) and `incidents` (the
incidents it caused that you can read, each with `missed_by`).

### Error signals

Production errors come back as cards (#4939), so the loop that builds a
product hears what broke without a person copying it across. It is off
until the root board's owner turns on **Error signals** on its Agentic
Building page (or `slipdock set-board <board> --error-signals on`,
`update_board` `error_signals`, `PATCH /api/boards/:board
{"error_signals": true}`); a sub-board reads its root's.

An error tracker (PostHog's webhook destination, a Sentry alert, anything
that can post JSON) then calls `POST /api/signals` with the board's
**deploy token**, the one CI records deploys with, never an API token:

| Field | | |
|---|---|---|
| `fingerprint` | required | the tracker's id for the error group, at most 200 characters |
| `title` | required | its first line, cut to 200 characters |
| `message` | optional | cut to 4 KB |
| `url` | optional | a link to the group in the tracker; `https` only |
| `environment` | optional | anything but `production` (or missing) is accepted and ignored |
| `seen_at` | optional | ISO 8601; now by default |

- **A new error group** becomes one card, `Error: <title>`, in the root's
  Housekeeping list (Backlog without one), profile `fix`, tag `bug`, origin
  `signal`. Its description quotes what the tracker said (as data, never
  instructions), links the tracker, and has a **Suspects** line: the last
  succeeded production deploy before the error was first seen, and the
  cards it shipped. That is a suggestion: who caused it is a person's call,
  so it never sets *Caused by* or *Missed by*.
- **The same fingerprint again** counts on that card, with a comment at
  most once a day saying how many more times it was seen.
- **After that card is done and a deploy has shipped since**, the error is
  back: a new card, naming the old one (*Came back after #123 was done*).
  Until a deploy ships, a done card keeps counting.
- **A storm** files at most 5 new cards an hour per tree. The rest are
  dropped and counted in one *Error signals dropped* alert on the root,
  which clears once a whole hour passes with none dropped.

It answers `201` with the new card, `200` when counted, `202` when dropped
or for an environment it ignores, `422` naming a bad field, and `404`
while the switch is off, as if the endpoint weren't there.

```sh
slipdock set-board <board> --error-signals on     # owner, root board
curl -X POST "$SLIPDOCK_URL/api/signals" -H "Authorization: Bearer $SLIPDOCK_DEPLOY_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"fingerprint": "abc123", "title": "TypeError: x is undefined", "url": "https://tracker.example.com/issues/1"}'
```

---

← [Dependencies](dependencies.md) · [Contents](../manual.md) · [Subcards and templates](subcards-and-templates.md) →

[Slipdock — the manual](../manual.md)

## Quick actions

Quick actions are buttons on the top line of an open card, above its title.
Each one does something to the card when you click it, such as moving it,
flagging it, tagging it or commenting on it. There is no confirmation.

A board's owner sets them up in the board's settings, on the **Quick
actions** tab (`/boards/:id/settings?tab=quick`). Each button has:

- **Label**: what the button says (up to 40 characters; no icon or colour).
- **What it does**: a sentence, such as "Move to the Done list if not
  assigned". A model turns it into conditions and actions when you save, the
  same way it reads an [automation](automations-and-alerts.md), and the tab
  reads it back as a sentence so you can check it. A sentence it can't turn
  into actions is refused with the reason, and nothing is saved.
- **Show on cards in**: the lists whose cards show the button. Tick none and
  it shows on cards in every list.
- **Close the card after executing**: when ticked, the card closes once the
  button has run, as if you had clicked its close x.

Editing a button's label, lists or checkbox keeps its actions as they are.
Changing its sentence has the model read it again.

When you click a button:

- If its conditions hold ("if not assigned"), its actions run on the card
  straight away. The activity names the button as who made the change.
- If they don't, nothing changes, and the card says so.
- A button that couldn't do one of its actions says which one, and leaves
  the card open.

The buttons show only to people who can change the card. Only the board's
owner can add, edit or remove them.

Buttons use the automations' actions, except **Send to runner**: a runner's
job belongs to an automation rule. To send a card to a runner with a button,
have the button move it (or tag it) and let a rule on that list send it on:
the button's move sets off the board's rules as any move does.

## From the API, the CLI and MCP

Agents and scripts use quick actions too, with the same permissions: the
board's list, adding, editing and removing are its owner's; a card's buttons,
and running one, are for whoever can change the card. A button is named by
its id or its label.

| | API | CLI | MCP |
|---|---|---|---|
| The board's buttons | `GET /api/boards/:board/quick-actions` | `slipdock quick-actions <board>` | |
| Add one | `POST /api/boards/:board/quick-actions` | `slipdock new-quick-action <board> <label> <what it does…>` | |
| Change one | `PATCH /api/boards/:board/quick-actions/:id` | `slipdock set-quick-action <board> <action> …` | |
| Remove one | `DELETE /api/boards/:board/quick-actions/:id` | `slipdock delete-quick-action <board> <action>` | |
| A card's buttons | `GET /api/cards/:id/quick-actions` | `slipdock run-quick-action <card>` | `quick_actions` |
| Run one on a card | `POST /api/cards/:id/quick-actions/:action/run` | `slipdock run-quick-action <card> <action>` | `quick_actions` with `run` |

Adding or changing one takes `label`, `columns` (the lists' names or ids;
none for every list), `close_after`, and what it does: either `source`, the
sentence the model reads (as in the settings, on your AI model), or `spec`,
its conditions and actions written out (`{"conditions": [...], "actions":
[...]}`, as `slipdock automation-help` gives them, less `runner`), kept as
given with no model. With a `spec` and no `source`, the sentence is what the
spec does, in words.

Running one answers `ran` false with the `reason` when the card doesn't meet
its conditions, and otherwise one line per action in `results`, with `ok`
when they all worked. `close_after` only closes the card in the web app.

---

← [Automations and alerts](automations-and-alerts.md) · [Contents](../manual.md) · [Runners](runners.md) →

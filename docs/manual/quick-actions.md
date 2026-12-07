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
job belongs to an automation rule, so use an automation for that. Quick
actions are in the web app only for now: the API, the CLI and MCP don't list
or run them (card #4527 adds them).

---

← [Automations and alerts](automations-and-alerts.md) · [Contents](../manual.md) · [Runners](runners.md) →

#!/usr/bin/env bash
# End to end in a real browser (#4733): the At a glance page with cards
# overdue, due today, flagged and in progress across two boards, a machine
# reporting its load with a runner building a card, and a queued job. The
# numbers across the top, the urgency bands, the machine's gauge and its
# runner's job, the queue, the board bars, and the page at 1440 and 390
# without running off the side. Light and dark.
#
#   PORT=4143 SHOTS=/tmp/shots tools/e2e/world.sh
#
# Needs playwright-core on NODE_PATH and Chromium at CHROME_PATH.
source "$(dirname "$0")/lib.sh"
mix tailwind slipdock > /dev/null 2>&1
e2e_start

e2e_seed '
  alias Slipdock.{Boards, Machines, Repo}
  alias Slipdock.Runners.{Job, MachineRunners}
  {:ok, user} = Slipdock.Accounts.get_or_create_user_by_email("e2e@example.com")
  kb = Boards.get_board!('"$KB"')
  hunt = Boards.get_board!('"$HUNT"')
  col = fn b, cat -> Enum.find(b.columns, &(&1.category == cat)) || hd(b.columns) end
  today = Date.utc_today()
  card = fn b, cat, attrs -> {:ok, c} = Boards.Cards.create_card(col.(b, cat), attrs); c end
  card.(kb, "todo", %{"title" => "Renew the domain", "due_date" => Date.add(today, -2)})
  card.(kb, "todo", %{"title" => "Send the invoice", "due_date" => today, "priority" => "high"})
  card.(hunt, "todo", %{"title" => "Reply to the recruiter", "due_date" => Date.add(today, 3)})
  c = card.(hunt, "todo", %{"title" => "Answer the open question"})
  Repo.update!(Ecto.Changeset.change(c, flags: ["waiting"]))
  card.(kb, "todo", %{"title" => "Fix the login bug", "priority" => "critical"})
  building = card.(kb, "doing", %{"title" => "Build the glance page"})
  queued = card.(kb, "todo", %{"title" => "Next in line"})
  {:ok, key, _} = Machines.create_enrolment_key(user, [kb.id])
  {:ok, {_, m}} = Machines.enrol_with_key(key, %{"hostname" => "build-box", "os" => "linux", "arch" => "amd64"})
  Slipdock.Machines.Vitals.record(m, %{"load1" => "6.2", "cpus" => "8", "mem_total_mb" => "32000", "mem_available_mb" => "12000"})
  {:ok, r} = MachineRunners.add_runner(m, kb, %{"pool" => "dev", "config" => %{"directory" => "/srv/src/keystone"}})
  now = DateTime.utc_now(:second)
  Repo.update!(Ecto.Changeset.change(r, last_seen_at: now))
  Repo.insert!(%Job{board_id: kb.id, root_board_id: kb.id, card_id: building.id, pool: "dev", kind: "claude", runner_id: r.id, prompt: "Work it", status: "running", claimed_at: DateTime.add(now, -900), step: "Running the tests"})
  Repo.insert!(%Job{board_id: kb.id, root_board_id: kb.id, card_id: queued.id, pool: "dev", kind: "claude", prompt: "Work it", status: "queued"})
' > /dev/null

node tools/e2e/world.mjs "$LINK" "$BASE"

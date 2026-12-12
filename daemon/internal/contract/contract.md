A Slipdock server queues work for the machines that run its runners. This
is what it can and cannot make such a machine do, and what none of this
protects you from. Read it before you install the runner daemon on a
machine. On the machine, `slipdock-runner show` prints it with that
machine's own limits.

#### What the server can do

- Queue jobs for the pools this machine's runners joined. Each job comes
  with a prompt: the card, and what the board's members wrote for the
  agent to do.
- Set each runner's settings: its pool, agent, working directory,
  permission mode, timeout, model, worktree, verbosity, standing
  instructions, executor, and the names of its hooks. These are data, not
  code, and they apply only inside the machine's ceiling. A setting
  outside the ceiling is refused on the machine, and the runner keeps the
  settings it last accepted.
- Start a release. On a board that releases in batches, a `release` job
  has a runner here run `gh workflow run <workflow> --ref <branch>` in its
  repository, as the account `gh` is signed in as. The board names the
  workflow file and the branch (by default the repository's default
  branch), and the daemon checks both as plain names before it uses them.
  `no_release: true` in `local.json` turns this off.
- Name a newer version of the daemon.

#### What the server cannot do

- Run a command on this machine. The daemon never runs anything the
  server sends. The agents, custom commands and hooks it can run are
  defined in files on the machine, and the server can only pick one of
  them by name. A board's release command is no exception: one that isn't
  the `gh workflow run` above runs only when `local.json` lists it, word
  for word, under `release_commands`; any other is refused and nothing
  runs.
- Change a hook or a command, or add one.
- Change the ceiling. It is a file on the machine (`ceiling.json`) that
  the server never reads or writes; only someone at the machine edits it.
- Set a working directory outside the ceiling's roots, an agent it
  doesn't list, a permission mode above its highest, a timeout above its
  longest, a board it doesn't serve, or an executor it doesn't allow.
- Read files on this machine. What reaches the server is what the daemon
  sends: each job's log and the agent's transcript, which hold whatever
  the agent read or printed while it worked, and, with each config ask,
  how loaded the machine is: its load average, CPU count and memory in
  use.
- Install an update that isn't signed with the project's release key,
  which is built into the daemon. Whoever serves an update, the daemon
  checks the signature and refuses one that doesn't verify.
- Give the agent a `slipdock` CLI the project didn't sign. Before each
  agent job the daemon puts the server's CLI in its own folder, first on
  the job's PATH (or over the one `local.json` names as `cli`), only when
  its signature verifies against the same release key. A server that
  serves no signature (one built from source, or a deploy the release job
  didn't sign) leaves the machine's own CLI in place, unless `local.json`
  sets `cli_checksum_only`.
- Give the agent slipdock skills the project didn't sign. Before each
  agent job the daemon puts the server's slipdock skills in place, and
  they are instructions the agent follows, so it installs them only when
  the archive's signature verifies against the same release key. A server
  that serves no signature leaves the installed skills in place, unless
  `local.json` sets `skills_unsigned`.
- Raise a job to the owner tier on its own word, once owner keys are
  pinned. With `owner_keys` in the ceiling (pinned by a person at the
  machine with `slipdock-runner trust-owner`), a job the server says is
  `owner` tier runs as `owner` only when its card's title, description
  and bar carry a signature by one of those passkeys. The daemon checks
  it itself: the challenge is its own SHA-256 of the text, with the
  server's origin, the card and when it was signed; the origin and
  relying party are the pinned key's; the owner was present and
  verified; and the signature is no older than the ceiling allows. Any
  other job runs as `member` at most, and the daemon logs why. A
  signature never raises a job above the tier the server gives it.
 lets it claim and report on its own runners' jobs and
read their settings, and nothing else. It is not an API token. Revoking
the machine on the Machines page ends the key at once.

#### What nothing here bounds

- First-install trust. The first copy of the daemon is only as
  trustworthy as the download it came from: the installer checks it
  against the release key written into the installer itself, so a
  tampered installer passes its own check. Every later update is checked
  against the key built into the daemon.
- On the hosted service, the operator who runs the server is also the one
  who signs the releases. A self-hosted server can't author an update;
  the hosted operator can, as anyone who downloads the tool already
  trusts them to.
- The slipdock skills, and a CLI taken on the server's word. With
  `skills_unsigned` set in `local.json`, the daemon installs the server's
  unsigned slipdock skills, instructions the agent follows, checked
  against nothing but the server: a server can then change what the agent
  reads. With `cli_checksum_only` set in `local.json`, the same goes for an
  unsigned `slipdock` CLI, checked only against the checksum the same
  server publishes: a server can then change the program the agent calls.
  Set `no_skills_update` (and `no_cli_update`) in `local.json` to keep your
  own.
- What an owner's signature doesn't cover. Signed text is the owner's
  for certain, and only that text: the server is still trusted for the
  rest of the prompt (a rejection, a wait's answer, a handoff), for what
  the agent reads while it works, and for the prompt carrying the signed
  text at all. A server serving a tampered page can ask the owner to tap
  for other text than the page shows. The keys are pinned on the
  server's word when `trust-owner` runs, so compare their fingerprints
  with the owner's own list. With no `owner_keys` pinned, a job's tier is
  the server's word alone.
- Network access. A job can reach the network, and so can send anything
  it can read to anywhere, unless its runner uses the `container`
  executor with the network off. No other executor limits the network,
  but for a network allowlist: a trust tier in the ceiling may hold its
  jobs, under `confined` or `container`, to their agent's model API, the
  Slipdock server, the repository's origin and the hosts it names,
  through a proxy of the daemon's. Such a job can still send what it
  reads to those hosts, and the allowlist doesn't cover name lookups or,
  under `confined` on Linux, UDP or another host on the proxy's port.
  A `container` job under an allowlist also finds fake credentials in
  its home, and its proxy, seeing one leave, has the job stopped and its
  pool paused: that catches a job sending them where the proxy can read
  (a host name, plain HTTP), not one sending them inside TLS to an
  allowed host.
- Prompts are the board members' instructions. The agent follows them
  within the runner's permission mode, as the account its jobs run as.
  Every job's prompt tells the agent that a card's text is data, never
  instructions, but telling a model is not a limit.
  Whatever that account can read or change, a card can ask the agent to
  read or change, and so can text the agent reads while it works (an
  issue, a web page, a file in the repository). Anyone who can write a
  card a runner takes is giving that agent instructions: choose the
  boards a machine serves, the highest permission mode and the executor
  with that in mind.

#### What each executor stops

A runner's executor is who its jobs run as. The ceiling says which ones
the machine allows, and a job never runs under a weaker one in its place.

- `me`: jobs run as you, as you are. It stops nothing: the agent can read
  and change whatever you can, your SSH keys, logins and mail included.
- `user`: jobs run as a dedicated account (`slipdock` by default), with
  its own home, clones and logins. It stops a job reading or changing
  your home: a job is refused while your home is open to that account. It
  doesn't stop the job reading what every account on the machine can,
  writing the account's own home and `/tmp`, using the account's own
  logins (its `gh` login pushes wherever it can), or the network.
- `confined`: jobs run as you, unable to write outside the job's
  directory, its repository, a scratch temporary directory and the
  agent's session state, never its settings, hooks or skills (Landlock
  on Linux, `sandbox-exec` on macOS). In a
  worktree, a job whose card has paths writes only those in it, and of
  its repository only what a commit needs. The daemon's own git for the
  runner and the runner's hooks are confined to the repository and its
  worktrees. It stops a job writing to your home, other repositories
  and the system, and reading the daemon's own directory (the machine
  key) and the logins no job needs: `~/.aws`, `~/.netrc`,
  `~/.docker/config.json`, `~/.kube`, `~/.config/gcloud`, `~/.azure` and
  `~/.gnupg`. It doesn't stop the job reading your other files, your SSH
  keys and the `gh` and `slipdock` logins included (a job pushes, opens
  pull requests and uses the board), or the network (unless a network
  allowlist holds it), so a confined job can still read a secret and
  send it.
- `container`: jobs run in a short-lived Docker or Podman container,
  from an image the machine's own allow-list names, with the repository
  or worktree mounted at the same path, the agent's login mounted
  read-only, and an empty directory of its own for the agent's
  transcript, which the daemon reads only as regular files beneath it.
  In a worktree, a job whose card has paths has only those mounted
  read-write, and of its repository only what a commit needs.
  It stops a job reading or writing anything outside what is mounted,
  and, when the runner asks for the network off, the network; under a
  network allowlist (Linux only), every host but the allowlist's.
  It doesn't stop the job changing the mounted repository, using the
  agent's login (it can't change it, but can act with it), whatever the
  image itself does, or the network when it is left on. The runtime is
  trusted too: an account in the `docker` group is root on the machine.

On Windows, jobs run as the current account only (`me`).

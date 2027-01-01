defmodule Slipdock.Boards.Board do
  use Ecto.Schema
  import Ecto.Query, only: [from: 2]
  import Ecto.Changeset

  schema "boards" do
    field :name, :string
    # A short, URL-safe handle for the board: unique, at most 10 characters,
    # generated from the name and editable. See `code_from_name/2`.
    field :code, :string
    # The key that jumps to this board from the board switcher ("b"): one or
    # two characters, unique, taken from the name and editable. Only top-level
    # boards have one — the switcher never lists sub-boards.
    field :shortcut, :string
    field :description, :string
    field :color, :string, default: "indigo"
    # Budget voting: votes per person across the tree, and the most one
    # card may take from one person.
    field :vote_budget, :integer, default: 10
    field :vote_max, :integer, default: 5
    # The counter the next wiki page's number — and so its code, "W-31" —
    # comes from. Taken in the same transaction as the page's insert.
    field :page_seq, :integer, default: 0

    # What the foot of every list offers. All three add something to the
    # list; a board that never holds documents can turn that one off rather
    # than look at the button.
    field :add_card, :boolean, default: true
    field :add_page, :boolean, default: true
    field :add_document, :boolean, default: true

    # Whether this board's wiki pages carry the card contents under their
    # prose: status, checklist, links, fields, votes and comments. One switch
    # for the whole wiki; off hides them without deleting anything.
    field :page_card_features, :boolean, default: true

    # The view that opening the board lands on, from the board index, the
    # board switcher and favourites: one of `default_views/0`. nil is the
    # board itself. The view menu still reaches every view.
    field :default_view, :string
    # How the top of the board's wiki tree orders its pages, as a folder's
    # `sort` does for the folder (see `Slipdock.Wiki.Folder.sorts/0`). By
    # name unless someone chose otherwise (#789).
    field :wiki_sort, :string, default: "name"
    # Whether the wiki's tree shows folders' and pages' icons and colours
    # (#792); the main page always does.
    field :wiki_tree_icons, :boolean, default: true

    # A simple board is a plain to-do list: the project-tracking details
    # (see `technical_facets/0`) are hidden on its cards and its tiles, and
    # the Timeline and Prioritise views drop out of its view menu. The data
    # stays, so turning it off brings everything back.
    field :simple, :boolean, default: false

    # Whether the board page shows its pulse (#1113, `Slipdock.Pulse`) as a
    # strip of plain words above the lists. Off unless the owner turns it
    # on; the numbers reach the API, MCP and the CLI either way.
    field :show_pulse, :boolean, default: false

    # Whether the board, and the boards under it, show on the At a glance
    # page (#4754, `Slipdock.World`). On unless someone turns it off, for a
    # demo, test or experimental board nobody needs to see there.
    field :in_glance, :boolean, default: true

    # Whether marking an open card complete from its Complete icon closes
    # the card and returns to the board (#3473). Off unless the owner turns
    # it on; marking it incomplete again never closes it.
    field :close_on_complete, :boolean, default: false

    # Whether people who can edit the board may share its cards, pages and
    # folders with others (#3558). Off unless the owner turns it on, and only
    # the owner may; read on the tree's top board, so a sub-board's own
    # value is never asked (`Slipdock.Policy`).
    field :editors_may_share, :boolean, default: false

    # Whether its owner's Waiting on you lists the tree's cards that have
    # sat in a doing list for an hour with nobody on them (#4373,
    # `Slipdock.Work`'s `needs_owner`). Off unless the owner turns it on;
    # read on the tree's top board, so a sub-board's own value is never asked.
    field :waiting_unowned, :boolean, default: false

    # Whether the board records deploys and shows delivery metrics (#1134,
    # `Slipdock.Deployments`, `Slipdock.Dora`). Off unless the owner turns it
    # on, and invisible while off: the deploy endpoint refuses posts for it.
    field :delivery_metrics, :boolean, default: false
    # The hash of the board's deploy token (`Slipdock.Deployments.issue_token/1`):
    # it records deploys for this board and does nothing else. Never set
    # through `changeset/2`.
    field :deploy_token_hash, :binary, redact: true
    # A regex finding card ids in commit messages, its first group the id;
    # nil is `#NNN` (`Slipdock.Deployments.card_refs/2`).
    field :card_ref_pattern, :string
    # The tag that marks the board's incident cards; nil is "incident". And
    # how many hours after a deploy a fix naming an incident makes that
    # deploy a failed change (`Slipdock.Deployments.Incidents`).
    field :incident_tag, :string
    field :hotfix_window_hours, :integer, default: 24
    # The not-shipped watch (#2819, `Slipdock.Deployments.NotShipped`): how
    # many minutes a merged card may go without a succeeded deploy naming it
    # before the board is told (0: never), and since when delivery metrics
    # have been on. Only cards merged after that count; never cast.
    field :not_shipped_minutes, :integer, default: 20
    field :delivery_metrics_since, :utc_datetime

    # Whether WIP limits hold automated work (#1116, KTD11): with it on, a
    # runner job or a list_top send whose card isn't already in progress
    # waits while the board's first doing list is at its limit. People's
    # drags only ever see the badge.
    field :automation_wip, :boolean, default: false

    # Agentic Building (#2011): the board menu's Agentic Building item and
    # its page, which hold every setting below about how agents build here
    # (see `Slipdock.AgenticBuilding`). Off hides them and changes nothing.
    field :agentic_building, :boolean, default: false

    # How long a finished runner job's live log stays, in hours, and how long
    # one that failed does (#1872). Read from the top board of the job.
    field :job_log_hours, :integer, default: 24
    field :failure_log_hours, :integer, default: 168

    # What the board calls a card's handoff where people read it, and what
    # the AI is told when it drafts one (#1212). nil is "Left off" and
    # `Slipdock.AI.HandoffDrafter.default_instructions/0`; see
    # `handoff_label/1` and `handoff_prompt/1`.
    field :handoff_label, :string
    field :handoff_prompt, :string

    # Verified work (#1620), every switch off by default. `bar_required`:
    # an agent writes a card's bar before work starts, and it locks then
    # (see `Slipdock.Verified`).
    field :bar_required, :boolean, default: false
    # Profiles (#1951): a card an agent claims or starts with no profile gets
    # one inferred (see `Slipdock.Profiles`). Off by default; its human tier
    # (#1952) reads it.
    field :profiles, :boolean, default: false
    # The human tier's changes to the defaults (#1952), profile => tier, only
    # the ones that differ (see `Slipdock.Profiles.tier/1`). Read from the
    # root board, so a tree has one set.
    field :profile_tiers, :map, default: %{}
    # `evidence_required` (#1632): an agent completing a card says what it
    # checked (and at which commit).
    field :evidence_required, :boolean, default: false
    # `verify_work` (#1633): an agent's completion waits, pending, for a
    # different agent or a person to accept or reject it.
    field :verify_work, :boolean, default: false
    # The runner pool a pending card is sent to as a `verify` job (#1634);
    # nil sends none, and the card waits for whoever decides it.
    field :verify_pool, :string
    # How many rejections a card may have before the next goes to a person
    # (#1779): it opens a wait on the board's owner. 0 is no limit.
    field :verify_rejection_limit, :integer, default: 2
    # Spot-checks (#1780): about 1 in N cards an agent accepted is queued
    # again for the verify pool as an audit. 0 audits none.
    field :verify_audit, :integer, default: 0
    # The live check: a verifier runs the app against the real services a
    # change calls (`Slipdock.Verified.LiveCheck`). Needs `verify_work`.
    field :verify_live, :boolean, default: false
    # A finding counted this many times gets a garden proposal drafted for
    # it (#1942, `Slipdock.Findings.Promote`). 0 is off.
    field :findings_propose_at, :integer, default: 3
    # How long an approval wait goes unanswered before its proposal stands
    # (#2096, `Slipdock.WaitDefaults`), in minutes; nil is off. Given as
    # `4h`, `90m`, `2d` or minutes at every door.
    field :wait_default_after, :integer
    # How carefully agents proceed on the tree (#3552, `Slipdock.Sensitivity`):
    # `low`, `medium` (as before) or `high`. Only the root's is read.
    field :sensitivity, :string, default: "medium"
    # Who a question goes to (#1949, `Slipdock.WaitRoutes`): a question kind
    # => the ids of the board's users it goes to, the first being who the
    # wait is on. Set through `WaitRoutes.set/3`, never cast.
    field :wait_routes, :map, default: %{}
    # How the board's verified work reaches the default branch (#1654):
    # "push" (the builder pushes it) or "pull_request" (the builder opens a
    # pull request, and accepting the card queues a merge job). pull_request
    # needs `verify_work`; see `ship_via_values/0`.
    field :ship_via, :string, default: "push"
    # How merged work reaches production (#2834, `Slipdock.Releases`):
    # "on_merge" (each merge deploys) or "batched" (merges wait for a
    # release), and the hours a merge may wait before it triggers one (nil
    # is off). Set and read on the tree's root board only.
    field :release_mode, :string, default: "on_merge"
    field :release_age_cap_hours, :integer
    # The command a release job runs on a runner (#2835); nil is the default
    # (`Slipdock.Releases.default_command/0`). The root board's, as the two
    # above.
    field :release_command, :string
    # Backpressure (#4947, `Slipdock.Runners.Backpressure`): new automated
    # work on the tree waits while this many of its items wait on a person.
    # 0 is off. The root board's, as the release settings.
    field :review_limit, :integer, default: 0
    # The rejection trip (#4948, `Slipdock.Runners.Backpressure`): the
    # tree's runners pause when `rejection_trip` of the last
    # `rejection_window` verify verdicts are rejections. A trip of 0 is off.
    # The root board's, as `review_limit`.
    field :rejection_trip, :integer, default: 0
    field :rejection_window, :integer, default: 10
    # Error signals (#4940, `Slipdock.Signals`): a tracker's errors come
    # back as cards. Off by default; the root board's, as the two above.
    field :error_signals, :boolean, default: false
    # The red release standing on the tree (#2838, #3179,
    # `Slipdock.Releases.red_release/1`): nil, or why (reason, stage,
    # run_url, sha, deployment_id, card_ids, fix_card_id, failed_at). It
    # holds nothing; the banner and the warnings say it. The root board's,
    # and written only by Releases, never by `changeset/2`. The column keeps
    # the name #2838 gave it: a rename would break a rollback (OPS-6).
    field :red_release, :map, source: :release_hold

    # The other addresses the board's card addresses take mail from (#1289),
    # besides each address owner's own: lower-cased, at most
    # `inbound_senders_limit/0`. See `permitted_sender?/2`.
    field :inbound_senders, {:array, :string}, default: []
    # The paths whose change a person approves before a card's pull request
    # merges (#3519), as globs: nil is `default_sensitive_paths/0`, [] none.
    # See `sensitive_paths/1`.
    field :sensitive_paths, {:array, :string}

    # What sort of board this is, when it is more than a board: "sprints"
    # makes every card a sprint and its subcards the sprint's work, and gives
    # the board New sprint and Add cards… (see `Slipdock.Sprints`). nil for an
    # ordinary board. Set by a template that carries a kind, or in settings.
    field :kind, :string
    # Where a sprint board's sprints are planned from: `[%{"board_id",
    # "column_ids"}]`, set through `Slipdock.Sprints.put_sources/3` (which
    # checks them) rather than the settings changeset.
    field :sprint_sources, {:array, :map}, default: []

    # The gardener's per-check switches and thresholds (W-1807): `%{check
    # key => %{"enabled" => bool, …}}`, written through
    # `Slipdock.Gardener.Settings.put/3`. A check not named takes its defaults.
    field :gardening, :map, default: %{}

    # Put away rather than deleted: an archived board drops off the index, the
    # switcher and quick add, but keeps everything on it. Only root boards are
    # archived — a sub-board goes away with the card it hangs off.
    field :archived_at, :utc_datetime

    # Set when this board lives inside a card (a "sub-board").
    belongs_to :parent_card, Slipdock.Boards.Card
    # The top-level board of the tree; nil on a root board. Tags are shared
    # across the whole tree and stored against the root.
    belongs_to :root, Slipdock.Boards.Board
    belongs_to :template, Slipdock.Boards.Template
    belongs_to :owner, Slipdock.Accounts.User

    # The tree's rollup (see Slipdock.Rollup), set when loaded through Slipdock.Boards.
    field :rollup, :map, virtual: true
    # Where the reader has put this board on their own index, and nil until
    # they have placed it (see Slipdock.Boards.BoardOrder). Set by
    # `Slipdock.Access.list_boards/2`.
    field :position, :integer, virtual: true
    # When anything last happened anywhere in this board's tree, set by
    # `Slipdock.Access.list_boards/2` so the index can sort and show it.
    field :last_activity_at, :utc_datetime, virtual: true
    # Each list's usual stay in seconds, keyed by list id (see
    # `Slipdock.Pulse.usual_stays/1`), set when loaded through Slipdock.Boards.
    field :usual_stays, :map, virtual: true, default: %{}
    # Whether a rule anywhere in its tree sends cards to a runner (see
    # `Slipdock.CardState.runner_tree?/1`): the board's Agent/Human filter is
    # offered only then. Set when loaded through Slipdock.Boards.
    field :runner_tree, :boolean, virtual: true, default: false

    has_many :columns, Slipdock.Boards.Column, preload_order: [asc: :position]
    has_many :cards, Slipdock.Boards.Card
    has_many :tags, Slipdock.Boards.Tag, preload_order: [asc: :name]
    # Like tags, milestones belong to the root board and are put on every
    # board of the tree when it is loaded.
    has_many :milestones, Slipdock.Boards.Milestone, preload_order: [asc: :date]
    # Custom fields, also root-scoped and copied onto every board of the tree.
    has_many :fields, Slipdock.Boards.FieldDefinition, preload_order: [asc: :position]
    has_many :saved_views, Slipdock.Boards.SavedView, preload_order: [asc: :name]
    # The board's wiki: a tree of Markdown pages (see `Slipdock.Wiki`).
    has_many :pages, Slipdock.Wiki.Page, preload_order: [asc: :position, asc: :title]

    timestamps(type: :utc_datetime)
  end

  @doc "The id of the root board of this board's tree."
  def root_id(%__MODULE__{root_id: nil, id: id}), do: id
  def root_id(%__MODULE__{root_id: root_id}), do: root_id

  @doc """
  Who owns the top of this board's tree — a sub-board belongs to whoever owns
  its root, not to nobody. Loaded on demand because a sub-board carries only
  `root_id`.
  """
  def root_owner_id(%__MODULE__{root_id: nil, owner_id: owner_id}), do: owner_id

  def root_owner_id(%__MODULE__{root_id: root_id}) do
    Slipdock.Repo.one(from(b in __MODULE__, where: b.id == ^root_id, select: b.owner_id))
  end

  def sub_board?(%__MODULE__{parent_card_id: id}), do: not is_nil(id)

  @name_length 80

  @doc """
  The name a sub-board takes from its card. Card titles may run to 200
  characters and a board name to #{@name_length}, so a long title is cut short.
  """
  def name_for_card(title) when is_binary(title) do
    if String.length(title) <= @name_length,
      do: title,
      else: String.slice(title, 0, @name_length - 1) |> String.trim_trailing() |> Kernel.<>("…")
  end

  @doc """
  The board's description as one line (#4177): its first line with text on
  it, read as Markdown and given as the words it shows, so `## About **this**`
  is `About this`. What every place that shows the description in passing
  uses; the toolbar's Description button shows the whole of it. nil when
  there is no text.
  """
  def summary(%__MODULE__{description: description}), do: summary(description)

  def summary(text) when is_binary(text) do
    text
    |> String.split("\n")
    |> Enum.find_value(fn line ->
      case line |> markdown_words() |> String.trim() do
        "" -> nil
        words -> words
      end
    end)
  end

  def summary(_), do: nil

  # The words a line of Markdown shows: its text and code, without the marks.
  defp markdown_words(line) do
    case MDEx.parse_document(line) do
      {:ok, doc} -> doc |> words() |> IO.iodata_to_binary() |> String.replace(~r/\s+/, " ")
      _ -> line
    end
  end

  defp words(%MDEx.Text{literal: literal}), do: literal
  defp words(%MDEx.Code{literal: literal}), do: literal
  defp words(%MDEx.HtmlInline{literal: literal}), do: literal
  defp words(%MDEx.HtmlBlock{literal: literal}), do: literal
  defp words(%MDEx.CodeBlock{literal: literal}), do: literal
  defp words(%MDEx.SoftBreak{}), do: " "
  defp words(%MDEx.LineBreak{}), do: " "
  defp words(%{nodes: nodes}) when is_list(nodes), do: Enum.map(nodes, &words/1)
  defp words(_), do: ""

  @doc "Whether the board has been put away."
  def archived?(%__MODULE__{archived_at: at}), do: not is_nil(at)

  @code_length 10

  @doc "The longest a board code may be."
  def code_length, do: @code_length

  @doc """
  A code for a board named `name`: lower case, words joined by hyphens and cut
  to #{@code_length} characters — "QVM V1 Remediation" becomes "qvm-v1-rem".

  `taken` says which codes are already in use, either as an enumerable of codes
  or as a function taking a code and returning true when it is taken. When the
  first choice is taken a number is appended (within the length limit), and if
  that runs out a random code is used.
  """
  def code_from_name(name, taken \\ []) do
    taken? = taken_predicate(taken)

    base =
      case cut(sanitize_code(name), @code_length) do
        "" -> "board"
        code -> code
      end

    if taken?.(base) do
      Enum.find_value(2..999, fn n ->
        suffix = Integer.to_string(n)
        candidate = cut(base, @code_length - String.length(suffix)) <> suffix
        if taken?.(candidate), do: nil, else: candidate
      end) || random_code(taken?)
    else
      base
    end
  end

  @doc """
  Turns anything into the shape a code has to take: lower case, runs of other
  characters collapsed to a single hyphen, no hyphen at either end. The result
  is not cut to length, so an over-long code from a form still fails validation
  rather than being silently trimmed.
  """
  def sanitize_code(value) do
    value
    |> to_string()
    |> String.downcase()
    |> :unicode.characters_to_nfd_binary()
    # Accents come off their letters in NFD; drop them rather than let them
    # turn into hyphens, so "Núñez" is "nunez".
    |> String.replace(~r/\p{Mn}/u, "")
    |> String.replace(~r/[^a-z0-9]+/u, "-")
    |> String.trim("-")
  end

  defp cut(code, length) do
    code |> String.slice(0, max(length, 1)) |> String.trim("-")
  end

  @shortcut_length 2
  # The characters a shortcut may use, in the order they are handed out: the
  # home keys first, then the rest of the letters, then the digits.
  @shortcut_chars ~w(a s d f k j l g h w e r t y u i o p v b c n m x z q
                     1 2 3 4 5 6 7 8 9 0)

  @doc "The longest a board shortcut may be."
  def shortcut_length, do: @shortcut_length

  @doc """
  The key that jumps to a board named `name` from the board switcher.

  The name gets first refusal — the initials of its words, then every other
  letter in it — so "Marketing" is `m` and "Product Launch" is `p` then `l`.
  Once those are taken the remaining characters are handed out in home-key
  order, and after that pairs of them, the way `code_from_name/2` falls back.

  `taken` says which shortcuts are already in use, either as an enumerable or
  as a function taking a shortcut and returning true when it is taken.
  """
  def shortcut_from_name(name, taken \\ []) do
    taken? = taken_predicate(taken)

    letters =
      name
      |> to_string()
      |> String.downcase()
      |> :unicode.characters_to_nfd_binary()
      |> String.replace(~r/\p{Mn}/u, "")

    initials = Regex.scan(~r/(?<![a-z0-9])[a-z0-9]/, letters) |> List.flatten()
    rest = Regex.scan(~r/[a-z0-9]/, letters) |> List.flatten()
    pairs = for a <- @shortcut_chars, b <- @shortcut_chars, do: a <> b

    Enum.find(initials ++ rest ++ @shortcut_chars ++ pairs, &(not taken?.(&1)))
  end

  @doc "Turns anything into the shape a shortcut has to take: lower case, letters and digits."
  def sanitize_shortcut(value) do
    value
    |> to_string()
    |> String.downcase()
    |> :unicode.characters_to_nfd_binary()
    |> String.replace(~r/[^a-z0-9]/u, "")
  end

  defp taken_predicate(fun) when is_function(fun, 1), do: fun

  defp taken_predicate(codes) do
    set = MapSet.new(codes)
    &MapSet.member?(set, &1)
  end

  defp random_code(taken?) do
    Stream.repeatedly(fn ->
      6
      |> :crypto.strong_rand_bytes()
      |> Base.encode32(case: :lower, padding: false)
      |> String.slice(0, @code_length)
    end)
    |> Enum.find(&(not taken?.(&1)))
  end

  @kinds ~w(sprints)

  @doc "The kinds a board may be, besides an ordinary board (nil)."
  def kinds, do: @kinds

  @doc """
  Whether the board is a person's Knowledge Base (W-2201): a wiki and nothing
  else, kept out of every list of boards and first in their wiki's tree. Set
  only by `Slipdock.Wiki.KnowledgeBase`, never in settings, so "wiki" is not
  among `kinds/0`.
  """
  def wiki?(%__MODULE__{kind: "wiki"}), do: true
  def wiki?(_), do: false

  @doc "Whether the board is a sprint board: its cards are sprints."
  def sprints?(%__MODULE__{kind: "sprints"}), do: true
  def sprints?(_), do: false

  @doc "Whether the board is a simple one: a to-do list without the tracking details."
  def simple?(%__MODULE__{simple: true}), do: true
  def simple?(_), do: false

  @default_handoff_label "Left off"
  @handoff_label_length 40
  @handoff_prompt_length 4000

  @doc """
  What the board calls a card's handoff where people read it (#1212):
  its own label, or "Left off".
  """
  def handoff_label(%__MODULE__{handoff_label: label}) when is_binary(label) and label != "",
    do: label

  def handoff_label(_), do: @default_handoff_label

  def default_handoff_label, do: @default_handoff_label

  @doc """
  The board's own instructions for drafting a handoff (#1212), or nil for the
  built-in ones.
  """
  def handoff_prompt(%__MODULE__{handoff_prompt: prompt}) when is_binary(prompt) and prompt != "",
    do: prompt

  def handoff_prompt(_), do: nil

  def handoff_limits, do: %{label: @handoff_label_length, prompt: @handoff_prompt_length}

  @inbound_senders_limit 50

  @doc "How many other senders a board's card addresses may take mail from."
  def inbound_senders_limit, do: @inbound_senders_limit

  @doc """
  Whether `address` is one of the board's permitted senders (#1289): mail
  from it to any of the board's card addresses is taken as though the
  address's owner had sent it.
  """
  def permitted_sender?(%__MODULE__{inbound_senders: senders}, address)
      when is_list(senders) and is_binary(address),
      do: Enum.member?(senders, Slipdock.Email.normalize(address))

  def permitted_sender?(_board, _address), do: false

  # The senders as the form, the API or the CLI give them: a list, or one
  # string of addresses split by commas, semicolons or whitespace. Trimmed,
  # lower-cased and each kept once, in the order given.
  defp split_senders(senders) when is_binary(senders),
    do: senders |> String.split(~r/[\s,;]+/, trim: true) |> split_senders()

  defp split_senders(senders) when is_list(senders) do
    senders
    |> Enum.map(&(&1 |> to_string() |> Slipdock.Email.normalize()))
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  defp split_senders(nil), do: []
  defp split_senders(other), do: other

  @default_sensitive_paths [
    ".github/workflows/**",
    ".github/actions/**",
    ".git/hooks/**",
    ".claude/**",
    ".gitconfig",
    ".gitmodules",
    ".gitattributes",
    "**/Makefile",
    "**/package.json",
    "**/.npmrc",
    "**/setup.py",
    "**/pyproject.toml"
  ]

  @sensitive_paths_limit 100

  @doc """
  The paths a board starts with whose change a person approves before a
  card's pull request merges (#3519): CI workflows, git hooks and config,
  the agent's own settings, and the files that run code as a package
  installs.
  """
  def default_sensitive_paths, do: @default_sensitive_paths

  @doc "The board's sensitive paths: its own list, or the defaults when it has none."
  def sensitive_paths(%__MODULE__{sensitive_paths: nil}), do: @default_sensitive_paths
  def sensitive_paths(%__MODULE__{sensitive_paths: paths}), do: paths

  # A list, or text one glob per line (or comma or space apart); "default"
  # or nil puts the defaults back.
  defp put_sensitive_paths(changeset, attrs) do
    key = if Map.has_key?(attrs, :sensitive_paths), do: :sensitive_paths, else: "sensitive_paths"

    case Map.fetch(attrs, key) do
      {:ok, value} when value in [nil, "default"] ->
        put_change(changeset, :sensitive_paths, nil)

      {:ok, value} when is_binary(value) ->
        put_change(
          changeset,
          :sensitive_paths,
          value |> String.split(~r/[\s,]+/, trim: true) |> Enum.uniq()
        )

      {:ok, value} when is_list(value) ->
        put_change(
          changeset,
          :sensitive_paths,
          value
          |> Enum.map(&String.trim(to_string(&1)))
          |> Enum.reject(&(&1 == ""))
          |> Enum.uniq()
        )

      _ ->
        changeset
    end
    |> validate_length(:sensitive_paths,
      max: @sensitive_paths_limit,
      message: "can be at most %{count} paths"
    )
    |> validate_change(:sensitive_paths, fn field, paths ->
      case Enum.filter(paths, &(String.length(&1) > 200 or String.contains?(&1, [",", " "]))) do
        [] -> []
        bad -> [{field, "aren't paths: #{Enum.join(bad, ", ")}"}]
      end
    end)
  end

  defp put_senders(changeset, attrs) do
    key = if Map.has_key?(attrs, :inbound_senders), do: :inbound_senders, else: "inbound_senders"

    case Map.fetch(attrs, key) do
      {:ok, value} ->
        cast(changeset, %{inbound_senders: split_senders(value)}, [:inbound_senders])

      :error ->
        changeset
    end
  end

  defp validate_senders(changeset) do
    changeset
    |> validate_length(:inbound_senders,
      max: @inbound_senders_limit,
      message: "can be at most %{count} addresses"
    )
    |> validate_change(:inbound_senders, fn field, senders ->
      case Enum.reject(senders, &Slipdock.Email.valid?/1) do
        [] -> []
        bad -> [{field, "aren't email addresses: #{Enum.join(bad, ", ")}"}]
      end
    end)
  end

  # The card facets a simple board hides — the ones that only mean something
  # to somebody tracking a project. Keys of `Slipdock.Swimlanes.Config.facets/1`.
  @technical_facets ~w(start_date percent_complete time dependencies)

  @doc "The card facets a simple board hides."
  def technical_facets, do: @technical_facets

  @doc "The card facets hidden on `board`: the technical ones when it is simple, else none."
  def hidden_facets(board), do: if(simple?(board), do: @technical_facets, else: [])

  # The views that are project tooling rather than a way of looking at a list.
  @technical_views [:timeline, :prioritise, :visualise]

  @doc "The view modes a simple board leaves out of its view menu."
  def hidden_views(board), do: if(simple?(board), do: @technical_views, else: [])

  # What a board can open on: its view modes, and its wiki.
  @default_views ~w(board swimlanes table timeline calendar outline narrative prioritise wiki)

  @doc "The views a board can be set to open on."
  def default_views, do: @default_views

  @doc """
  The view `board` opens on, as a string from `default_views/0`: its
  `default_view`, or "board" when that is unset or is a view the board hides
  (a simple board has no Timeline or Prioritise).
  """
  def home_view(%{default_view: view} = board) when view in @default_views do
    if Enum.member?(hidden_views(board), String.to_existing_atom(view)), do: "board", else: view
  end

  def home_view(_board), do: "board"

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(value), do: value

  defp pool_name(value) when is_binary(value),
    do: value |> String.trim() |> String.downcase() |> blank_to_nil()

  defp pool_name(value), do: value

  defp trim_to_nil(value) when is_binary(value), do: value |> String.trim() |> blank_to_nil()
  defp trim_to_nil(value), do: value

  # Unset and "board" mean the same, so both are stored as nil.
  defp default_view_to_nil("board"), do: nil
  defp default_view_to_nil(value), do: blank_to_nil(value)

  # Deliberately no `:owner_id`: this changeset is fed the board settings
  # form, and an owner who could set it could hand the board (and its quota)
  # to somebody else. The owner is fixed when the board is created (see
  # `Slipdock.Boards.create_board/2`) and moves only on account deletion.
  # `wait_default_after` (#2096) arrives as `4h`, `90m`, `2d`, minutes or
  # off; one that reads as none of them is kept as -1, which the changeset
  # refuses with the forms it takes.
  defp wait_default_minutes(attrs) when is_map(attrs) do
    key =
      cond do
        Map.has_key?(attrs, "wait_default_after") -> "wait_default_after"
        Map.has_key?(attrs, :wait_default_after) -> :wait_default_after
        true -> nil
      end

    case key && Slipdock.WaitDefaults.parse(attrs[key]) do
      nil -> attrs
      {:ok, minutes} -> Map.put(attrs, key, minutes)
      :error -> Map.put(attrs, key, -1)
    end
  end

  defp wait_default_minutes(attrs), do: attrs

  @doc "The wait routes (#1949), checked by `Slipdock.WaitRoutes.set/2` first."
  def wait_routes_changeset(board, routes), do: change(board, wait_routes: routes)

  def changeset(board, attrs) do
    board
    |> cast(attrs |> wait_default_minutes(), [
      :name,
      :code,
      :shortcut,
      :description,
      :color,
      :vote_budget,
      :vote_max,
      :add_card,
      :add_page,
      :add_document,
      :page_card_features,
      :simple,
      :show_pulse,
      :in_glance,
      :close_on_complete,
      :editors_may_share,
      :waiting_unowned,
      :delivery_metrics,
      :card_ref_pattern,
      :incident_tag,
      :hotfix_window_hours,
      :not_shipped_minutes,
      :automation_wip,
      :agentic_building,
      :job_log_hours,
      :failure_log_hours,
      :handoff_label,
      :handoff_prompt,
      :bar_required,
      :profiles,
      :profile_tiers,
      :evidence_required,
      :verify_work,
      :verify_pool,
      :verify_rejection_limit,
      :verify_audit,
      :verify_live,
      :findings_propose_at,
      :wait_default_after,
      :sensitivity,
      :ship_via,
      :release_mode,
      :release_age_cap_hours,
      :release_command,
      :review_limit,
      :rejection_trip,
      :rejection_window,
      :error_signals,
      :kind,
      :default_view
    ])
    |> put_senders(attrs)
    |> validate_senders()
    |> put_sensitive_paths(attrs)
    |> update_change(:verify_pool, &pool_name/1)
    |> validate_format(:verify_pool, Slipdock.Runners.Runner.name_format(),
      message: "must be a runner pool's name: lower case letters, digits, - or _"
    )
    |> validate_number(:verify_rejection_limit,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 50,
      message: "must be 0 (no limit) to 50"
    )
    |> validate_number(:job_log_hours,
      greater_than_or_equal_to: 1,
      less_than_or_equal_to: 8760,
      message: "must be 1 hour to 8760 (a year)"
    )
    |> validate_number(:failure_log_hours,
      greater_than_or_equal_to: 1,
      less_than_or_equal_to: 8760,
      message: "must be 1 hour to 8760 (a year)"
    )
    |> validate_number(:verify_audit,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 1000,
      message: "must be 0 (no audits) or N, to audit 1 in N accepted cards (at most 1000)"
    )
    |> validate_number(:findings_propose_at,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 100,
      message:
        "must be 0 (never) or how many times a finding is seen before it is proposed (at most 100)"
    )
    |> validate_number(:wait_default_after,
      greater_than: 0,
      less_than_or_equal_to: Slipdock.WaitDefaults.max_minutes(),
      message: "must be a time like 4h, 90m or 2d (at most 30d), or off"
    )
    |> update_change(:sensitivity, &Slipdock.Sensitivity.normalize/1)
    |> validate_inclusion(:sensitivity, Slipdock.Sensitivity.levels(),
      message: "must be low, medium or high"
    )
    |> validate_sensitivity_on_root()
    |> update_change(:profile_tiers, &Slipdock.Profiles.overrides/1)
    |> validate_change(:profile_tiers, fn _, tiers -> Slipdock.Profiles.tier_errors(tiers) end)
    |> put_ship_via()
    |> validate_release()
    |> validate_backpressure()
    |> refuse_tree_settings_on_sub_board()
    |> update_change(:handoff_label, &trim_to_nil/1)
    |> update_change(:handoff_prompt, &trim_to_nil/1)
    |> validate_length(:handoff_label, max: @handoff_label_length)
    |> validate_length(:handoff_prompt, max: @handoff_prompt_length)
    |> update_change(:kind, &blank_to_nil/1)
    |> update_change(:default_view, &default_view_to_nil/1)
    |> validate_inclusion(:default_view, @default_views,
      message: "must be one of: #{Enum.join(@default_views, ", ")}"
    )
    |> validate_inclusion(:kind, @kinds, message: "must be one of: #{Enum.join(@kinds, ", ")}")
    |> update_change(:code, &sanitize_code/1)
    |> update_change(:shortcut, &sanitize_shortcut/1)
    |> validate_required([:name, :code])
    |> validate_length(:code, max: @code_length)
    |> validate_format(:code, ~r/^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$/,
      message: "must be letters, digits and hyphens"
    )
    |> unique_constraint(:code, message: "is already used by another board")
    |> validate_length(:shortcut, min: 1, max: @shortcut_length)
    |> validate_format(:shortcut, ~r/^[a-z0-9]+$/, message: "must be letters or digits")
    |> unique_constraint(:shortcut, message: "is already used by another board")
    |> validate_number(:vote_budget, greater_than_or_equal_to: 0, less_than_or_equal_to: 1000)
    |> validate_number(:vote_max, greater_than_or_equal_to: 1, less_than_or_equal_to: 1000)
    |> validate_length(:name, min: 1, max: @name_length)
    |> validate_inclusion(:color, Slipdock.Palette.names())
    |> update_change(:card_ref_pattern, &blank_to_nil/1)
    |> update_change(:incident_tag, &(&1 |> blank_to_nil() |> incident_tag_to_nil()))
    |> validate_length(:incident_tag, max: 50)
    |> validate_number(:hotfix_window_hours,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 24 * 30
    )
    |> validate_number(:not_shipped_minutes,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 7 * 24 * 60,
      message: "must be 0 (never) to 10080 minutes (a week)"
    )
    |> validate_change(:card_ref_pattern, &validate_card_ref_pattern/2)
    |> put_delivery_metrics_since()
  end

  # Since when the board has recorded deploys (#2819): set as delivery
  # metrics are turned on and forgotten as they are turned off, so the
  # not-shipped watch never counts a card merged before then.
  defp put_delivery_metrics_since(changeset) do
    case fetch_change(changeset, :delivery_metrics) do
      {:ok, true} -> put_change(changeset, :delivery_metrics_since, DateTime.utc_now(:second))
      {:ok, _off} -> put_change(changeset, :delivery_metrics_since, nil)
      :error -> changeset
    end
  end

  @release_modes ~w(on_merge batched)

  @doc "How a board's merged work can reach production (#2834): `on_merge` or `batched`."
  def release_modes, do: @release_modes

  # The release settings (#2834) belong to the tree: set on its root, read
  # from there by `Slipdock.Releases`, so a sub-board refuses them.
  defp validate_release(changeset) do
    changeset
    |> update_change(:release_mode, fn
      value when is_binary(value) ->
        value |> String.trim() |> String.downcase() |> String.replace("-", "_")

      value ->
        value
    end)
    |> validate_inclusion(:release_mode, @release_modes, message: "must be on_merge or batched")
    |> validate_number(:release_age_cap_hours,
      greater_than_or_equal_to: 1,
      less_than_or_equal_to: 8760,
      message: "must be 1 hour to 8760 (a year), or blank for off"
    )
    |> validate_release_command()
  end

  # One line a runner's shell runs (#2835). Blank is the default: the cast
  # has already made a blank one nil.
  defp validate_release_command(changeset) do
    changeset
    |> update_change(:release_command, fn
      value when is_binary(value) -> String.trim(value)
      value -> value
    end)
    |> validate_length(:release_command, max: 500)
    |> validate_format(:release_command, ~r/\A[^\r\n\x00]*\z/, message: "must be one line")
  end

  # The longest window the rejection trip looks back over (#4948).
  @max_rejection_window 100

  # The backpressure settings (#4947): how much may wait on a person before
  # new automated work waits too. Read from the root by
  # `Slipdock.Runners.Backpressure`.
  defp validate_backpressure(changeset) do
    changeset
    # Blank or null is off.
    |> update_change(:review_limit, &(&1 || 0))
    |> validate_number(:review_limit,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 1000,
      message: "must be 0 (off) to 1000"
    )
    # The rejection trip (#4948): N of the last M verdicts. Blank is off,
    # and a blank window the default 10.
    |> update_change(:rejection_trip, &(&1 || 0))
    |> update_change(:rejection_window, &(&1 || 10))
    # At most the window, below, so at most its own most.
    |> validate_number(:rejection_trip,
      greater_than_or_equal_to: 0,
      message: "must be 0 (off) or more"
    )
    |> validate_number(:rejection_window,
      greater_than_or_equal_to: 1,
      less_than_or_equal_to: @max_rejection_window,
      message: "must be 1 to #{@max_rejection_window} verdicts"
    )
    |> validate_trip_in_window()
  end

  # N of the last M can't ask for more rejections than the window holds.
  defp validate_trip_in_window(changeset) do
    trip = get_field(changeset, :rejection_trip)
    window = get_field(changeset, :rejection_window)

    if trip > window,
      do: add_error(changeset, :rejection_trip, "can't be more than the window (#{window})"),
      else: changeset
  end

  # The settings that belong to the whole tree: set on its root and read
  # from there, so a sub-board refuses them.
  @tree_settings [
    :release_mode,
    :release_age_cap_hours,
    :release_command,
    :review_limit,
    :rejection_trip,
    :rejection_window,
    :error_signals
  ]

  @doc "The settings set on a tree's root board only, which a sub-board refuses."
  def tree_settings, do: @tree_settings

  defp refuse_tree_settings_on_sub_board(changeset) do
    case get_field(changeset, :root_id) do
      nil -> changeset
      root_id -> refuse_on_sub_board(changeset, root_id)
    end
  end

  defp refuse_on_sub_board(changeset, root_id) do
    @tree_settings
    |> Enum.filter(&Map.has_key?(changeset.changes, &1))
    |> Enum.reduce(changeset, fn field, cs ->
      add_error(cs, field, "is set on the tree's root board (#{root_code(root_id)})")
    end)
  end

  defp root_code(root_id),
    do: Slipdock.Repo.one(from(b in __MODULE__, where: b.id == ^root_id, select: b.code))

  @ship_via ~w(push pull_request)

  @doc "How a board's verified work can ship (#1654): `push` or `pull_request`."
  def ship_via_values, do: @ship_via

  @doc "Whether `board` ships its verified work by pull request (#1654)."
  def ships_by_pr?(%__MODULE__{ship_via: "pull_request", verify_work: true}), do: true
  def ships_by_pr?(_board), do: false

  # pull_request needs verification (the merge waits for the acceptance),
  # and turning verification off ships by push again (#1654).
  defp put_ship_via(changeset) do
    changeset =
      changeset
      |> update_change(:ship_via, fn
        value when is_binary(value) ->
          value |> String.trim() |> String.downcase() |> String.replace("-", "_")

        value ->
          value
      end)
      |> validate_inclusion(:ship_via, @ship_via, message: "must be push or pull_request")

    cond do
      get_field(changeset, :ship_via) != "pull_request" ->
        changeset

      get_field(changeset, :verify_work) != true and get_change(changeset, :verify_work) == false ->
        put_change(changeset, :ship_via, "push")

      get_field(changeset, :verify_work) != true ->
        add_error(
          changeset,
          :ship_via,
          "can be pull_request only on a board that verifies work: turn on verify_work " <>
            "(an agent's completion waits for acceptance, and the merge follows it)"
        )

      true ->
        changeset
    end
  end

  # A pattern must compile and capture the card id in its first group.
  defp validate_card_ref_pattern(field, pattern) do
    cond do
      String.length(pattern) > 200 ->
        [{field, "must be at most 200 characters"}]

      match?({:error, _}, Regex.compile(pattern)) ->
        [{field, "is not a valid regular expression"}]

      not capturing_group?(pattern) ->
        [{field, "must capture the card id in a group, like #(\\d+)"}]

      true ->
        []
    end
  end

  # The default is stored as nil, so a later change of default reaches it.
  defp incident_tag_to_nil(nil), do: nil

  defp incident_tag_to_nil(tag),
    do: if(String.downcase(String.trim(tag)) == "incident", do: nil, else: String.trim(tag))

  # An unescaped `(` that doesn't start a non-capturing or other `(?…)` group.
  defp capturing_group?(pattern), do: Regex.match?(~r/(?<!\\)\((?!\?)/, pattern)

  # A tree's sensitivity is its root's (#3552): a sub-board's is never read,
  # so a write to one is refused rather than ignored.
  defp validate_sensitivity_on_root(changeset) do
    case get_change(changeset, :sensitivity) &&
           Slipdock.Sensitivity.sub_board_error(changeset.data) do
      nil -> changeset
      false -> changeset
      message -> add_error(changeset, :sensitivity, message)
    end
  end
end

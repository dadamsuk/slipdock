defmodule Slipdock.Boards.Card do
  use Ecto.Schema
  import Ecto.Changeset

  @priorities ~w(none low medium high critical)
  # `stuck` is the health monitor's (see `Slipdock.Health`): work it found
  # stuck and couldn't fix. Taking it off marks the incident handled.
  @flags ~w(flagged blocked review waiting starred stuck)
  @borders ~w(border_top border_right border_bottom border_left)a
  # The check that should have caught an incident (#1946); `none` is a person
  # saying no check could have.
  @layers ~w(bar rules ci verify audit none)

  # The readers below match on *shape* rather than on `%Card{}`, because a
  # wiki page placed on the board carries the same facets under the same names
  # (see `Slipdock.Wiki.Page`) and the views should not have to ask which they
  # are holding. Everything that *writes* still takes a card and nothing else.

  schema "cards" do
    field :title, :string
    # A label for when space is tight, and its folder's name on disk (W-2201):
    # `Slipdock.Boards.ShortNames` keeps it, unless a person has edited it.
    field :short_name, :string
    field :short_name_edited, :boolean, default: false
    field :description, :string
    field :position, :integer, default: 0
    field :priority, :string, default: "none"
    field :flags, {:array, :string}, default: []
    field :start_date, :date
    field :due_date, :date
    # How precisely the card is scheduled (see Slipdock.Dates); dates are
    # snapped to whole buckets at any precision but "day".
    field :date_precision, :string, default: "day"
    field :completed, :boolean, default: false
    # When it was last completed; nil while it is open. Set by `changeset/2`
    # whenever `completed` changes, and what a sprint's burndown reads.
    field :completed_at, :utc_datetime
    # How far through the work is, 0–100, as stated by whoever is doing it;
    # nil when nobody has said. Independent of `completed`.
    field :percent_complete, :integer
    # Set when a person states it (#1881): an epic's % complete then stays
    # as they said rather than following its subcards. Clearing it lets it
    # follow them again (`Slipdock.EpicLog`).
    field :percent_by_hand, :boolean, default: false
    # Time tracking (see Slipdock.TimeTracking): spent and estimate in whole
    # minutes, shown in `time_unit`; a running timer is when it started.
    field :time_spent, :integer
    field :time_estimate, :integer
    field :time_unit, :string, default: "hours"
    field :timer_started_at, :utc_datetime
    field :color, :string
    # A palette colour on each edge of the card's front (#1209), apart from
    # its cover; nil is no border there.
    field :border_top, :string
    field :border_right, :string
    field :border_bottom, :string
    field :border_left, :string
    field :archived_at, :utc_datetime
    # Snoozed (W-1803): left out of the lists, My work and the runner's pick
    # until `snoozed_until`, then woken to the top of its list by the
    # scheduler (see `Slipdock.Snooze`). Only `Slipdock.Snooze` writes these.
    field :snoozed_until, :utc_datetime
    field :snoozed_at, :utc_datetime
    field :snooze_note, :string
    field :snooze_notify, :boolean, default: false
    field :snooze_wake_on_activity, :boolean, default: true
    # What done means for this card (#1631), on a board that asks for it
    # before work starts; `bar_locked_at` is when work started and it locked.
    # Set only through `Slipdock.Verified`'s checks in `Boards.Cards.update_card/3`.
    field :bar, :string
    # Who wrote the title, description and bar (#3516): user ids, 0 for
    # someone with no account here, -1 for an agent at member tier
    # (`Slipdock.Runners.TrustTier`). Nil on a
    # card from before it was kept. Set by `Boards.Cards`, never cast.
    field :text_by, {:array, :integer}
    # The root owner's passkey signature over the title, description and bar
    # (#3532, `Slipdock.Intent`): the assertion (base64url, with the origin
    # and the signer), when it was signed, and SHA-256 of the canonical text.
    # Set by `Slipdock.Intent`, cleared by `Boards.Cards` on an edit, never cast.
    field :signature, :map
    field :signed_at, :utc_datetime
    field :signed_hash, :binary
    # The paths this card's work will touch (#1628), as globs relative to
    # the repository: `lib/slipdock/runners/**`. See `Slipdock.Lanes`.
    field :paths, {:array, :string}, default: []
    field :bar_locked_at, :utc_datetime
    # What an agent checked when it completed the card, and the commit it
    # checked at (#1632). Cleared when the card is reopened on a board that
    # asks for it; posted as a comment when it completes, so it is kept.
    field :evidence, :string
    field :evidence_commit, :string
    # The structured parts (#1623): the branch, the test files added or
    # changed, and the suite's result: %{"result" => "passed" | "failed",
    # "passed" => n, "failed" => n}. Shape is checked, not truth.
    field :evidence_branch, :string
    field :evidence_tests, {:array, :string}
    field :evidence_suite, :map
    # The pull request the work is in (#1654), on a board that ships by
    # pull request: an http(s) URL. A merge job merges it once accepted.
    field :evidence_pr, :string
    # The commit a person approved merging (#3519), when its pull request
    # changes the board's sensitive paths. Set by `Slipdock.Verified`.
    field :merge_approved_commit, :string
    # Why the card changes no code (#1938): on a board that ships by pull
    # request, a card with nothing to commit names this in place of a pull
    # request, and accepting it merges nothing.
    field :evidence_no_code, :string
    # What kind of change it is (#1951): one of `Slipdock.Profiles.names/0`,
    # or nil. Inferred when an agent claims or starts it on a board with
    # `profiles` on (`Boards.Cards.infer_profile/2`), and set at every door.
    field :profile, :string
    # Release when done (#4182): on a batched tree, this card's merge asks
    # for a release (`Slipdock.Releases.card_merged/1`). Cast at every door.
    field :release_when_done, :boolean, default: false
    # Who or what made it (#2778): one of `Slipdock.Origin.names/0`, and the
    # runner job when an agent made it during one. Not cast: `Boards` sets
    # them when the card is made, from who made it. Nil on older cards.
    field :origin, :string
    field :origin_job_id, :integer
    # Where it came from (#2018): "inferred", or set by a "person", an
    # "agent" or a "rule"; nil without a profile, or where nobody recorded
    # it. Not cast: `Boards` sets it with the profile, from who wrote it.
    field :profile_source, :string
    # Where an agent's completion stands on a board that verifies work
    # (#1633): nil, "pending", "accepted" or "rejected"; the reason given
    # (a rejection's is required), the commit the verifier checked at, who
    # submitted it and who decided (`Slipdock.Actor` maps), and when.
    # Never cast: only `Slipdock.Verified` sets them.
    field :verify_state, :string
    field :verify_note, :string
    field :verify_commit, :string
    # The commit its pull request was merged as (#1657), on a board that
    # ships by pull request: from the merge job, or a person's say.
    field :merge_sha, :string
    field :verify_submitter, :map
    field :verify_by, :map
    field :verify_at, :utc_datetime
    # How many times its submitted work was rejected (#1624).
    field :verify_rejections, :integer, default: 0
    # The last decision's verdict in parts (#1778, `Slipdock.Verified.Checks`).
    # Never cast: only `Slipdock.Verified.decide/5` sets it.
    field :verify_checks, :map
    # The assignees an agent put on the card (#1659), so a rejection takes
    # off the builder's own assignment and leaves a person's. Never cast:
    # `Slipdock.Verified.assigned/4` keeps it.
    field :agent_assignee_ids, {:array, :integer}, default: []

    # Set by Slipdock.Rollup when the card is loaded through Slipdock.Boards:
    # progress, effective dates and health rolled up from its subcards.
    field :rollup, :map, virtual: true
    # Formula field results, set by Slipdock.Fields.decorate/2: `computed` is
    # keyed by field id, `scores` by field key.
    field :computed, :map, virtual: true, default: %{}
    field :scores, :map, virtual: true, default: %{}
    # The values its front shows (#3609): `[{field, text}]` for the fields
    # with Show on cards, in field order, empty ones left out.
    field :front_fields, {:array, :any}, virtual: true, default: []
    # A person field's people (#3625), set by Slipdock.Fields.decorate/2:
    # `%{field_id => {ids, people}}`, read by `Slipdock.Fields.people/2`
    # while the card still holds those ids.
    field :field_people, :map, virtual: true, default: %{}
    # Whether the card is a document — a file and nothing else (see
    # Slipdock.Kinds). nil means nobody has said, and a card loaded with its
    # attachments is asked directly; the rollup's light cards set it because
    # they have none.
    field :document, :boolean, virtual: true
    # Set on a dependency stub by Slipdock.Access.hide_unreadable_dependencies/3
    # when the reader can't see the card at the other end: its title is
    # replaced and only its state, which the computed `blocked` needs, is kept.
    field :hidden, :boolean, virtual: true, default: false
    # Set on a dependency stub (`Slipdock.Boards.dependency_query/0`): the
    # card is awaiting verification on a board that ships by push, so its
    # work is on the default branch already and it counts as finished for
    # the cards that depend on it (#1661, `Slipdock.Verified.released?/2`).
    field :verify_released, :boolean, virtual: true, default: false
    # What is happening to it (#1117): a `Slipdock.CardState`, set when it is
    # loaded through `Slipdock.Boards` for a board, a listing or on its own.
    field :state, :any, virtual: true
    # What in its sub-board's tree waits on the reader (#2095): an entry of
    # `Slipdock.Work.Tree.of/2`, set by the board page for the tile.
    field :waiting_on_me, :any, virtual: true

    belongs_to :board, Slipdock.Boards.Board
    belongs_to :column, Slipdock.Boards.Column
    # A card can be assigned to several people: `assignees` is all of them,
    # `assignee` the lead — the first — kept in step by Slipdock.Boards so the
    # views that colour or sort by one person still have one.
    belongs_to :assignee, Slipdock.Accounts.User
    belongs_to :snoozed_by, Slipdock.Accounts.User

    many_to_many :assignees, Slipdock.Accounts.User,
      join_through: "card_assignees",
      join_keys: [card_id: :id, user_id: :id],
      on_replace: :delete,
      preload_order: [asc: :name, asc: :email]

    many_to_many :tags, Slipdock.Boards.Tag,
      join_through: "card_tags",
      on_replace: :delete,
      preload_order: [asc: :name]

    # Dependencies: a card is blocked by the cards in `blocked_by` and blocks
    # the cards in `blocks`. Both sides are rows in card_dependencies.
    many_to_many :blocked_by, Slipdock.Boards.Card,
      join_through: "card_dependencies",
      join_keys: [blocked_id: :id, blocker_id: :id],
      preload_order: [asc: :title]

    many_to_many :blocks, Slipdock.Boards.Card,
      join_through: "card_dependencies",
      join_keys: [blocker_id: :id, blocked_id: :id],
      preload_order: [asc: :title]

    # A stand-in: the card sprint planning leaves in the slot a card it pulled
    # in used to hold (see Slipdock.Sprints.add_cards/2). It has no state of
    # its own — what it shows is read live from the card it points at — and
    # nil when the real card has since been deleted, which is why there is no
    # foreign key behind it.
    belongs_to :stand_in_for, __MODULE__
    # The deploy this incident card says caused it (#1134), set with
    # `Slipdock.Deployments.Incidents.link/2`, never through the changeset.
    belongs_to :caused_by_deployment, Slipdock.Deployments.Deployment
    # An incident (#1946): the card whose shipping caused this one, and the
    # check that should have caught it (`layers/0`). Set by a person, or an
    # agent told to; `Slipdock.Incidents` checks the cause can be read and
    # keeps the finding on it.
    belongs_to :caused_by, __MODULE__
    field :missed_by, :string

    # A recurring card (W-1802): the series this card is an instance of, and
    # the series it is the current instance of (the one the next is copied
    # from). See `Slipdock.Recurrence`.
    belongs_to :series, Slipdock.Recurrence.Series
    has_one :recurrence, Slipdock.Recurrence.Series, foreign_key: :card_id

    # Subcards live on a board owned by this card.
    has_one :sub_board, Slipdock.Boards.Board, foreign_key: :parent_card_id

    has_many :checklist_items, Slipdock.Boards.ChecklistItem, preload_order: [asc: :position]
    has_many :comments, Slipdock.Boards.Comment, preload_order: [desc: :inserted_at]

    has_many :attachments, Slipdock.Boards.Attachment,
      preload_order: [asc: :inserted_at, asc: :id]

    # Links out of the system: web pages, shared drives, files elsewhere.
    has_many :urls, Slipdock.Boards.CardUrl, preload_order: [asc: :inserted_at, asc: :id]

    has_many :status_updates, Slipdock.Boards.StatusUpdate,
      preload_order: [desc: :inserted_at, desc: :id]

    # Where it was left (W-1804): every note written, and the newest alone,
    # which `Slipdock.Boards` preloads as `handoff` (nil until one is written;
    # a cleared one is a row with no next step).
    has_many :handoffs, Slipdock.Boards.Handoff, preload_order: [desc: :id]
    has_one :handoff, Slipdock.Boards.Handoff

    # Waiting on a person (#1114): every question asked on it, and the open
    # one alone, which `Slipdock.Boards` preloads as `wait` (nil when none).
    has_many :waits, Slipdock.Boards.Wait, preload_order: [desc: :id]
    has_one :wait, Slipdock.Boards.Wait

    has_many :field_values, Slipdock.Boards.FieldValue
    has_many :votes, Slipdock.Boards.Vote
    # Typed links (see Slipdock.Boards.CardLink), both directions.
    has_many :links_out, Slipdock.Boards.CardLink, foreign_key: :from_id
    has_many :links_in, Slipdock.Boards.CardLink, foreign_key: :to_id

    timestamps(type: :utc_datetime)
  end

  def priorities, do: @priorities

  @doc "The checks an incident can say missed it (#1946)."
  def layers, do: @layers

  @doc "Whether the card is a stand-in for a card sprint planning took away."
  def stand_in?(%{stand_in_for_id: id}) when not is_nil(id), do: true
  def stand_in?(_), do: false

  @doc """
  Everybody the card is assigned to, lead first. Falls back to the lead alone
  when the set isn't loaded, and to nobody when neither is.
  """
  def assignees(%{assignees: people} = item) when is_list(people) do
    case Map.get(item, :assignee_id) do
      nil -> people
      id -> Enum.sort_by(people, &(&1.id != id))
    end
  end

  def assignees(%{assignee: %Slipdock.Accounts.User{} = user}), do: [user]
  def assignees(_), do: []

  @doc "Whether `user_id` is one of the people the card is assigned to."
  def assigned_to?(item, user_id) do
    Map.get(item, :assignee_id) == user_id or Enum.any?(assignees(item), &(&1.id == user_id))
  end

  def flags, do: @flags

  @doc "The four edge-colour fields, top first and clockwise (#1209)."
  def borders, do: @borders

  @doc "Whether the card is snoozed at `now`: `snoozed_until` is still ahead."
  def snoozed?(item, now \\ DateTime.utc_now())

  def snoozed?(%{snoozed_until: %DateTime{} = until}, now),
    do: DateTime.compare(until, now) == :gt

  def snoozed?(_, _), do: false

  @doc "The latest stated health (\"on_track\", \"at_risk\", \"off_track\") or nil."
  def stated_health(%{status_updates: [%{health: h} | _]}), do: h
  def stated_health(%{rollup: %{stated: h}}), do: h
  def stated_health(_), do: nil

  @doc """
  The card's handoff, when it is loaded, has not been cleared and the card is
  still open: what its front marks and its panel leads with. A completed card
  keeps its note, but nobody needs telling where to pick it up.
  """
  def open_handoff(%{completed: true}), do: nil

  def open_handoff(%{handoff: %Slipdock.Boards.Handoff{} = h}),
    do: if(Slipdock.Boards.Handoff.cleared?(h), do: nil, else: h)

  def open_handoff(_), do: nil

  @doc "The card's open wait, when it is loaded: what its front shows (#1114)."
  def open_wait(%{wait: %Slipdock.Boards.Wait{closed_at: nil} = w}), do: w
  def open_wait(_), do: nil

  @doc """
  The series this card is the current instance of, when it is loaded: what
  the ↻ on its front marks (W-1802). Older instances of a series don't carry
  the mark; the series has moved on from them.
  """
  def recurrence(%{recurrence: %Slipdock.Recurrence.Series{} = s}), do: s
  def recurrence(_), do: nil

  @doc "The goal cards this card contributes to (link stubs), when links are loaded."
  def goals(%{links_out: links}) when is_list(links),
    do: for(%{kind: "contributes", to: %__MODULE__{} = goal} <- links, do: goal)

  def goals(_), do: []

  @doc "The cards contributing to this one, when links are loaded."
  def contributions(%{links_in: links}) when is_list(links),
    do: for(%{kind: "contributes", from: %__MODULE__{} = card} <- links, do: card)

  def contributions(_), do: []

  @doc "Votes on the card, all people together (0 when votes aren't loaded)."
  def vote_total(%{votes: votes}) when is_list(votes),
    do: votes |> Enum.map(& &1.count) |> Enum.sum()

  def vote_total(_), do: 0

  @doc "Whether the card is scheduled more coarsely than to the day."
  def fuzzy?(%{date_precision: p}), do: not Enum.member?([nil, "day"], p)
  def fuzzy?(_), do: false

  @doc """
  Whether an unfinished, unarchived card still blocks this one. A blocker
  awaiting verification on a board that ships by push counts as finished
  (`verify_released`, #1661).
  """
  def blocked?(%{blocked_by: blockers}) when is_list(blockers) do
    Enum.any?(blockers, &open_blocker?/1)
  end

  def blocked?(_), do: false

  @doc "Progress of the subcards as `{done, total}` (active cards only), or nil without a sub-board."
  def subcard_progress(%{sub_board: %{cards: cards}}) when is_list(cards) do
    active = Enum.reject(cards, &(not is_nil(&1.archived_at)))
    {Enum.count(active, & &1.completed), length(active)}
  end

  def subcard_progress(_), do: nil

  @doc """
  Progress as `{done, total}` counting every leaf beneath the card (from the
  rollup), else the direct subcards, else nil.
  """
  def progress(%{rollup: %{total: total, done: done, children: n}}) when n > 0,
    do: {done, total}

  def progress(item), do: subcard_progress(item)

  @doc "The rolled-up health: `:done`, `:blocked`, `:late` or `:ok` (nil without a rollup)."
  def health(%{rollup: %{health: health}}), do: health
  def health(_), do: nil

  @doc "The card's own start date, else the one rolled up from its subcards."
  def effective_start(%{rollup: %{start: %Date{} = d}}), do: d
  def effective_start(%{start_date: d}), do: d
  def effective_start(_), do: nil

  @doc "The card's own due date, else the one rolled up from its subcards."
  def effective_due(%{rollup: %{due: %Date{} = d}}), do: d
  def effective_due(%{due_date: d}), do: d
  def effective_due(_), do: nil

  def start_derived?(%{rollup: %{start_derived?: v}}), do: v
  def start_derived?(_), do: false
  def due_derived?(%{rollup: %{due_derived?: v}}), do: v
  def due_derived?(_), do: false

  @doc "Days the subcards begin after this card's own start date (0 if none)."
  def start_slip(%{rollup: %{start_slip: n}}), do: n
  def start_slip(_), do: 0

  @doc "Days the subcards end after this card's own due date (0 if none)."
  def due_slip(%{rollup: %{due_slip: n}}), do: n
  def due_slip(_), do: 0

  @doc """
  Days this card is itself past its own due date, today. Nothing to do with
  the subcards — a card can be past its due date with every subcard still
  ahead of schedule, and the two numbers are reported separately for exactly
  that reason.
  """
  def days_past_due(card, today \\ Date.utc_today())

  def days_past_due(%{due_date: %Date{} = due, completed: false}, today) do
    if Date.compare(today, due) == :gt, do: Date.diff(today, due), else: 0
  end

  def days_past_due(_, _), do: 0

  @doc "The blockers that are still open."
  def open_blockers(%{blocked_by: blockers}) when is_list(blockers) do
    Enum.filter(blockers, &open_blocker?/1)
  end

  def open_blockers(_), do: []

  @doc "Whether `blocker` still holds up the cards that depend on it (see `blocked?/1`)."
  def open_blocker?(blocker) do
    not blocker.completed and is_nil(blocker.archived_at) and
      Map.get(blocker, :verify_released) != true
  end

  @doc """
  Open blockers scheduled to finish after this card is due to start: the
  plan contradicts the dependency. Uses the blockers' own dates.
  """
  def violated_blockers(card) do
    case effective_start(card) || effective_due(card) do
      nil ->
        []

      starts ->
        Enum.filter(open_blockers(card), fn b ->
          case Map.get(b, :due_date) || Map.get(b, :start_date) do
            %Date{} = ends -> Date.compare(ends, starts) == :gt
            _ -> false
          end
        end)
    end
  end

  @doc "The first day a card occupies: its start date, else its due date."
  def starts_on(%{start_date: %Date{} = d}), do: d
  def starts_on(%{due_date: d}), do: d
  def starts_on(_), do: nil

  @doc "The last day a card occupies: its due date, else its start date."
  def ends_on(%{due_date: %Date{} = d}), do: d
  def ends_on(%{start_date: d}), do: d
  def ends_on(_), do: nil

  @bar_length 4000

  @doc "How long a card's bar may be (#1631)."
  def bar_length, do: @bar_length

  def changeset(card, attrs) do
    card
    |> cast(Slipdock.Lanes.split_paths(attrs), [
      :title,
      :short_name,
      :description,
      :position,
      :priority,
      :flags,
      :start_date,
      :due_date,
      :date_precision,
      :completed,
      :percent_complete,
      :time_spent,
      :time_estimate,
      :time_unit,
      :color,
      :border_top,
      :border_right,
      :border_bottom,
      :border_left,
      :bar,
      :evidence,
      :evidence_commit,
      :evidence_branch,
      :evidence_tests,
      :evidence_suite,
      :evidence_pr,
      :evidence_no_code,
      :profile,
      :release_when_done,
      :paths,
      :caused_by_id,
      :missed_by,
      :board_id,
      # Not `:column_id`: a card changes list only through `Boards.Cards.move_card/4`
      # and `move_card_to_board/3`, which record who moved it.
      :assignee_id
    ])
    |> validate_required([:title, :board_id, :column_id])
    |> validate_length(:title, min: 1, max: 200)
    |> update_change(:bar, &tidy_short_name/1)
    |> validate_length(:bar, max: @bar_length)
    |> Slipdock.Lanes.validate_paths()
    |> update_change(:profile, &tidy_profile/1)
    |> validate_change(:profile, fn _, profile ->
      if Slipdock.Profiles.name?(profile),
        do: [],
        else: [profile: Slipdock.Profiles.unknown_message()]
    end)
    |> update_change(:evidence, &tidy_short_name/1)
    |> validate_length(:evidence, max: @bar_length)
    |> update_change(:evidence_commit, &tidy_short_name/1)
    |> validate_format(:evidence_commit, ~r/\A[0-9a-fA-F]{4,64}\z/,
      message: "must be a commit id (4 to 64 hex digits)"
    )
    |> update_change(:evidence_branch, &tidy_short_name/1)
    |> validate_length(:evidence_branch, max: 200)
    |> update_change(:evidence_pr, &tidy_short_name/1)
    |> validate_length(:evidence_pr, max: 500)
    |> validate_format(:evidence_pr, ~r{\Ahttps?://[^\s/]+/\S+\z},
      message: "must be the pull request's URL (https://…)"
    )
    |> update_change(:evidence_no_code, &tidy_short_name/1)
    |> validate_length(:evidence_no_code, max: 1000)
    |> update_change(:evidence_tests, &tidy_tests/1)
    |> validate_length(:evidence_tests, max: 200, message: "lists at most 200 files")
    |> validate_change(:evidence_tests, fn _, tests ->
      if Enum.all?(tests || [], &(String.length(&1) <= 300)),
        do: [],
        else: [evidence_tests: "has a path over 300 characters"]
    end)
    |> update_change(:evidence_suite, &tidy_suite/1)
    |> validate_change(:evidence_suite, &validate_suite/2)
    |> update_change(:short_name, &tidy_short_name/1)
    |> validate_length(:short_name, max: Slipdock.Boards.ShortNames.max_length())
    |> Slipdock.Boards.ShortNames.put()
    |> validate_inclusion(:priority, @priorities)
    |> update_change(:missed_by, &tidy_short_name/1)
    |> validate_inclusion(:missed_by, @layers,
      message: "must be one of the checks: #{Enum.join(@layers, ", ")}"
    )
    |> validate_subset(:flags, @flags)
    |> update_change(:date_precision, fn
      "" -> "day"
      p -> p
    end)
    |> validate_inclusion(:date_precision, Slipdock.Dates.precision_keys())
    |> validate_dates()
    |> snap_dates()
    |> update_change(:color, fn
      "" -> nil
      c -> c
    end)
    |> validate_inclusion(:color, [nil | Slipdock.Palette.names()])
    |> validate_borders()
    |> validate_number(:percent_complete,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 100
    )
    |> update_change(:time_unit, fn
      "" -> "hours"
      u -> u
    end)
    |> validate_inclusion(:time_unit, Slipdock.TimeTracking.unit_keys())
    |> validate_number(:time_spent,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: Slipdock.TimeTracking.max_minutes()
    )
    |> validate_number(:time_estimate,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: Slipdock.TimeTracking.max_minutes()
    )
    |> stamp_completed()
  end

  # Test files as a list, trimmed, blanks and repeats gone; none is nil.
  defp tidy_tests(tests) when is_list(tests) do
    case tests
         |> Enum.map(&String.trim(to_string(&1)))
         |> Enum.reject(&(&1 == ""))
         |> Enum.uniq() do
      [] -> nil
      tests -> tests
    end
  end

  defp tidy_tests(tests), do: tests

  # A suite's result with string keys; an empty one is nil.
  defp tidy_suite(suite) when is_map(suite) do
    case Map.new(suite, fn {k, v} -> {to_string(k), v} end)
         |> Map.take(~w(result passed failed)) do
      empty when map_size(empty) == 0 -> nil
      suite -> suite
    end
  end

  defp tidy_suite(suite), do: suite

  defp validate_suite(_field, nil), do: []

  defp validate_suite(_field, suite) do
    count? = &(is_nil(&1) or (is_integer(&1) and &1 >= 0))

    cond do
      not Enum.member?(["passed", "failed"], suite["result"]) ->
        [evidence_suite: "needs a result: passed or failed"]

      not (count?.(suite["passed"]) and count?.(suite["failed"])) ->
        [evidence_suite: "counts must be whole numbers, 0 or more"]

      true ->
        []
    end
  end

  defp tidy_short_name(nil), do: nil

  defp tidy_short_name(name) do
    case String.trim(name) do
      "" -> nil
      name -> name
    end
  end

  # A profile is one lower-case word; blank clears it (#1951).
  defp tidy_profile(profile) when is_binary(profile),
    do: profile |> tidy_short_name() |> then(&(&1 && String.downcase(&1)))

  defp tidy_profile(profile), do: profile

  defp validate_borders(changeset) do
    Enum.reduce(@borders, changeset, fn field, cs ->
      cs
      |> update_change(field, fn
        "" -> nil
        c -> c
      end)
      |> validate_inclusion(field, [nil | Slipdock.Palette.names()])
    end)
  end

  defp stamp_completed(changeset) do
    case fetch_change(changeset, :completed) do
      {:ok, true} -> put_change(changeset, :completed_at, DateTime.utc_now(:second))
      {:ok, false} -> put_change(changeset, :completed_at, nil)
      :error -> changeset
    end
  end

  defp validate_dates(changeset) do
    start = get_field(changeset, :start_date)
    due = get_field(changeset, :due_date)

    if start && due && Date.compare(start, due) == :gt,
      do: add_error(changeset, :start_date, "must be on or before the due date"),
      else: changeset
  end

  # At a precision coarser than a day the card fills whole buckets: the start
  # snaps to the beginning of its bucket, the due date to the end of its.
  defp snap_dates(%{valid?: false} = changeset), do: changeset

  defp snap_dates(changeset) do
    precision = get_field(changeset, :date_precision) || "day"

    if precision == "day" do
      changeset
    else
      changeset
      |> snap(:start_date, &Slipdock.Dates.bucket_start(&1, precision))
      |> snap(:due_date, &Slipdock.Dates.bucket_end(&1, precision))
    end
  end

  defp snap(changeset, field, fun) do
    case get_field(changeset, field) do
      %Date{} = d ->
        snapped = fun.(d)
        if snapped == d, do: changeset, else: put_change(changeset, field, snapped)

      _ ->
        changeset
    end
  end
end

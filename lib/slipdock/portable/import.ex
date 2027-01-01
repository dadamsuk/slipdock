defmodule Slipdock.Portable.Import do
  @moduledoc """
  Reading a portable document back in and building the board trees it holds —
  see `Slipdock.Portable` for the format.

  A document is somebody else's file, so it is checked whole before anything
  is built: its version, its shape, its size and the quota. After that every
  row goes in through its own schema's changeset, and a row that is refused is
  named in the report rather than failing the import. What has to wait for
  every row to exist — dependencies, page parents, rewritten page codes,
  backlinks — is done afterwards, mostly in `Slipdock.Portable.Refs`.
  """
  import Ecto.Query, warn: false

  alias Slipdock.Accounts.User

  alias Slipdock.Boards.{
    Board,
    Card,
    CardLink,
    CardUrl,
    ChecklistItem,
    Comment,
    FieldDefinition,
    FieldValue,
    Handoff,
    Milestone,
    SavedView,
    StatusUpdate,
    Tag,
    Wait
  }

  alias Slipdock.{Quota, Repo}
  alias Slipdock.Boards.Column
  alias Slipdock.Portable.Refs
  alias Slipdock.Search.Indexer
  alias Slipdock.Wiki.{Folder, Page}

  @format_version Slipdock.Portable.format_version()

  # The most of any one kind of row — lists, folders, checklist items, comments
  # and so on — a single document may hold. Cards and pages answer to the
  # quota; these do not, so without a ceiling one card could carry millions.
  @max_rows 50_000

  @skips {__MODULE__, :skips}

  @doc """
  Reads a document and builds the board trees in it, owned by `user`.

  Returns `{:ok, report}` or `{:error, reason}`. The report says what was made
  and what could not be — `%{boards: [...], cards: n, pages: n, skipped: [...]}`
  — because an import that half-worked in silence is the worst of the possible
  outcomes.

  Three things it does **not** do, each a decision:

  **It never merges.** A document always becomes new boards, even when a board
  of that name and code is already here. Merging means deciding, per card,
  whether "the same card" means the same title, and getting that wrong quietly
  destroys work; a second copy is obvious and a person can delete it. A code
  that is taken is regenerated, and the report says so.

  **Automation rules do not fire.** Cards are inserted directly rather than
  through `Boards.Cards.create_card/2`, because importing four hundred cards through
  the normal path would run every rule on the board four hundred times and
  email somebody about each. Rules are about what happens *here*, and an
  import is history arriving.

  **The quota is checked once, up front, against the whole document.** The card
  limit is there to be a nudge towards subscribing, and the honest way to apply
  it to a file holding 300 cards is to say "this will not fit" before making
  any of it — not to stop at card 41 and leave a half-built board.
  """
  @spec import(User.t(), map() | binary(), keyword()) :: {:ok, map()} | {:error, term()}
  def import(user, document, opts \\ [])

  def import(%User{} = user, document, opts) when is_binary(document) do
    case Jason.decode(document) do
      {:ok, decoded} -> import(user, decoded, opts)
      {:error, _} -> {:error, :not_json}
    end
  end

  def import(%User{} = user, %{} = document, opts) do
    document = atomise(document)

    with :ok <- check_format(document),
         {:ok, trees} <- trees_of(document),
         :ok <- check_shape(trees),
         :ok <- check_quota(user, trees) do
      Repo.transaction(fn ->
        Process.put(@skips, [])

        try do
          trees
          |> Enum.map(&import_tree(user, &1, opts))
          |> merge_reports()
          |> Map.update!(:skipped, &(&1 ++ Enum.reverse(Process.get(@skips))))
        after
          Process.delete(@skips)
        end
      end)
      |> case do
        {:ok, report} ->
          # Only once it has committed: the indexer reads the rows from
          # another process, and a rolled-back import has nothing to index.
          Indexer.enqueue_all(report.card_ids)
          Indexer.enqueue_pages(report.page_ids)
          {:ok, Map.drop(report, [:card_ids, :page_ids])}

        error ->
          error
      end
    end
  end

  defp trees_of(document) do
    case Map.get(document, :boards, []) do
      trees when is_list(trees) -> {:ok, trees}
      _ -> {:error, :not_a_slipdock_export}
    end
  end

  defp check_format(%{slipdock_portable: @format_version}), do: :ok

  defp check_format(%{slipdock_portable: other}) when is_integer(other),
    do: {:error, {:unsupported_version, other}}

  defp check_format(_), do: {:error, :not_a_slipdock_export}

  @doc "The most rows of any one kind a document may hold."
  def max_rows, do: @max_rows

  # A document is somebody else's file, so its shape is checked before anything
  # is built. Sub-boards are reached by following `subcards` from the root, so
  # a ref that is the root, or that two cards both claim, would build a board
  # inside itself or build it twice — forever, or 2^depth times. Refusing those
  # is enough to make the walk finite: every board is then reached at most once.
  defp check_shape(trees) do
    Enum.reduce_while(trees, :ok, fn tree, :ok ->
      case check_tree(tree) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp check_tree(%{root: %{ref: root_ref}} = tree) do
    claimed = for card <- rows(tree, :cards), ref = card[:subcards], do: ref

    cond do
      Enum.member?(claimed, root_ref) -> {:error, {:bad_sub_board, root_ref}}
      dup = first_duplicate(claimed) -> {:error, {:bad_sub_board, dup}}
      not rows_are_maps?(tree) -> {:error, :not_a_slipdock_export}
      true -> check_sizes(tree)
    end
  end

  defp check_tree(_), do: {:error, :not_a_slipdock_export}

  # Every row is read with `row[:key]`, which only a map answers. A file with a
  # string or a number where a card should be is not an export, and is turned
  # away here rather than crashing halfway through building it.
  @tree_rows ~w(boards cards pages tags fields folders milestones saved_views)a
  @owned_rows ~w(checklist comments status_updates handoffs waits urls fields links)a

  defp rows_are_maps?(tree) do
    boards = [tree.root | rows(tree, :boards)]
    owners = rows(tree, :cards) ++ rows(tree, :pages)

    Enum.all?(@tree_rows, &all_maps?(rows(tree, &1))) and
      Enum.all?(boards, &all_maps?(rows(&1, :lists))) and
      Enum.all?(owners, fn owner -> Enum.all?(@owned_rows, &all_maps?(rows(owner, &1))) end)
  end

  defp all_maps?(list), do: Enum.all?(list, &is_map/1)

  defp first_duplicate(refs) do
    Enum.reduce_while(refs, MapSet.new(), fn ref, seen ->
      if MapSet.member?(seen, ref), do: {:halt, ref}, else: {:cont, MapSet.put(seen, ref)}
    end)
    |> case do
      %MapSet{} -> nil
      ref -> ref
    end
  end

  defp check_sizes(tree) do
    boards = [tree.root | rows(tree, :boards)]
    owners = rows(tree, :cards) ++ rows(tree, :pages)

    counts = [
      boards: length(boards),
      lists: Enum.sum(Enum.map(boards, &length(rows(&1, :lists)))),
      tags: length(rows(tree, :tags)),
      fields: length(rows(tree, :fields)),
      folders: length(rows(tree, :folders)),
      milestones: length(rows(tree, :milestones)),
      saved_views: length(rows(tree, :saved_views)),
      checklist: sum_rows(owners, :checklist),
      comments: sum_rows(owners, :comments),
      status_updates: sum_rows(owners, :status_updates),
      handoffs: sum_rows(owners, :handoffs),
      waits: sum_rows(owners, :waits),
      urls: sum_rows(owners, :urls),
      field_values: sum_rows(owners, :fields),
      dependencies: sum_rows(owners, :blocked_by),
      links: sum_rows(owners, :links),
      tags_on_cards: sum_rows(owners, :tags),
      assignees: sum_rows(owners, :assignees)
    ]

    case Enum.find(counts, fn {_, count} -> count > @max_rows end) do
      nil -> :ok
      {kind, count} -> {:error, {:too_many, kind, count, @max_rows}}
    end
  end

  @doc "How a kind of row named in a `{:too_many, kind, …}` refusal reads in a sentence."
  def row_kind(kind), do: kind |> Atom.to_string() |> String.replace("_", " ")

  defp rows(%{} = doc, key) do
    case Map.get(doc, key) do
      list when is_list(list) -> list
      _ -> []
    end
  end

  defp rows(_, _), do: []

  defp sum_rows(docs, key), do: Enum.reduce(docs, 0, &(length(rows(&1, key)) + &2))

  # One question asked once, about the whole file. See the moduledoc above for
  # why this is not per card.
  defp check_quota(user, trees) do
    # Everything the file would add that counts as an item: cards and pages,
    # archived ones included — they are built all the same, and restoring them
    # afterwards is only refused one at a time. Attachments do not travel in an
    # export, so there is nothing to weigh against the storage limit here.
    wanted =
      trees
      |> Enum.flat_map(&(Map.get(&1, :cards, []) ++ Map.get(&1, :pages, [])))
      |> Enum.count()

    boards = Enum.count(trees)

    with :ok <- room_for(user, :items, wanted),
         :ok <- room_for(user, :boards, boards) do
      :ok
    end
  end

  # An expired trial refuses the whole file, like a full quota does.
  defp room_for(user, dimension, wanted) do
    case Quota.check(user, dimension, wanted) do
      :ok ->
        :ok

      {:error, :trial_expired} ->
        {:error, :trial_expired}

      {:error, _reason} ->
        %{remaining: remaining} = Quota.status(user, dimension)
        {:error, {Quota.limit_name(dimension), wanted, remaining}}
    end
  end

  defp import_tree(user, tree, opts) do
    root_doc = Map.fetch!(tree, :root)
    boards_doc = [root_doc | Map.get(tree, :boards, [])]
    cards_doc = Map.get(tree, :cards, [])
    pages_doc = Map.get(tree, :pages, [])

    {root, code_changed} =
      case insert_board(user, root_doc, nil, nil, opts) do
        {nil, _} -> Repo.rollback({:invalid, hd(Process.get(@skips))})
        inserted -> inserted
      end

    # Lists, then the things the root owns and every card in the tree points
    # at: tags and fields have to exist before a card can reference one.
    ids = %{
      boards: %{root_doc.ref => root.id},
      columns: insert_columns!(root, root_doc),
      tags: insert_tags!(root, Map.get(tree, :tags, [])),
      fields: insert_fields!(root, Map.get(tree, :fields, [])),
      folders: %{},
      cards: %{},
      pages: %{}
    }

    # Sub-boards hang off cards and their cards live on them, so the tree is
    # built a level at a time: this board's cards, then the sub-boards those
    # cards own, then their cards.
    ids = build_level(user, root, root_doc, boards_doc, cards_doc, ids, opts)

    ids = Map.put(ids, :folders, insert_folders!(Map.get(tree, :folders, []), ids))
    ids = Map.put(ids, :pages, insert_pages!(user, pages_doc, ids))

    # Second pass: everything pointing at something that had to exist first.
    Refs.link_pages!(pages_doc, ids)
    Refs.remap_page_links!(pages_doc, ids)
    link_cards!(cards_doc, ids)
    insert_milestones!(root, Map.get(tree, :milestones, []), ids)
    insert_saved_views!(root, Map.get(tree, :saved_views, []))
    Refs.settle_writing!(user, ids, opts)

    skipped = Enum.flat_map(cards_doc ++ pages_doc, &Refs.missing_people(&1, user))

    %{
      boards: [%{id: root.id, name: root.name, code: root.code}],
      cards: map_size(ids.cards),
      pages: map_size(ids.pages),
      card_ids: Map.values(ids.cards),
      page_ids: Map.values(ids.pages),
      skipped:
        Enum.uniq(skipped) ++
          if(code_changed,
            do: ["The code “#{root_doc[:code]}” was taken, so this board is “#{root.code}”."],
            else: []
          )
    }
  end

  # One board's cards, then a sub-board for each card that had one, then that
  # sub-board's cards — depth first, so a ref is always written before it is
  # read.
  defp build_level(user, board, board_doc, boards_doc, cards_doc, ids, opts) do
    mine = Enum.filter(cards_doc, &(&1[:board] == board_doc.ref))

    ids =
      Enum.reduce(mine, ids, fn card_doc, acc ->
        case insert_card!(user, board, card_doc, acc) do
          nil -> acc
          card -> put_in(acc, [:cards, card_doc[:ref]], card.id)
        end
      end)

    Enum.reduce(mine, ids, fn card_doc, acc ->
      card_id = acc.cards[card_doc[:ref]]

      case card_doc[:subcards] && Enum.find(boards_doc, &(&1[:ref] == card_doc[:subcards])) do
        nil ->
          acc

        # `check_shape/1` has already refused a document that could get here;
        # this is the backstop, so no ref is ever built twice.
        %{ref: ref} when is_map_key(acc.boards, ref) ->
          acc

        # The card it hangs off was refused, so there is nothing to hang it
        # off — and a sub-board with no card would surface as a root board.
        _sub_doc when is_nil(card_id) ->
          acc

        sub_doc ->
          case insert_board(user, sub_doc, card_id, board.root_id || board.id, opts) do
            {nil, _} ->
              acc

            {sub, _} ->
              acc = put_in(acc, [:boards, sub_doc.ref], sub.id)
              acc = Map.put(acc, :columns, Map.merge(acc.columns, insert_columns!(sub, sub_doc)))

              build_level(user, sub, sub_doc, boards_doc, cards_doc, acc, opts)
          end
      end
    end)
  end

  ## In: the inserts -------------------------------------------------------------

  # Every row goes through its schema's own changeset — the one the UI and the
  # API use — so a file cannot put anything here that could not have been typed
  # in: a `javascript:` link, a priority that is not one, a duplicate tag. A
  # row that fails is left out and named in the report, and whatever needed it
  # (a card on a list that was refused) is left out in turn. The fields a
  # changeset does not cast, the ones saying where a row belongs, are set on
  # the struct. Each insert is its own savepoint: Postgres abandons the whole
  # transaction at a failed constraint otherwise, and a duplicate tag would
  # take every row after it down too.
  defp known(value, keys), do: if(Enum.member?(keys, value), do: value)

  # A folder's or page's icon or colour that this server does not know is
  # dropped rather than costing the whole row (#792): it is only dress.
  defp dress(value, known), do: if(Enum.member?(known, value), do: value)

  defp text_upto(value, max) when is_binary(value), do: String.slice(String.trim(value), 0, max)
  defp text_upto(_value, _max), do: nil

  # A commit id that would be refused is dropped rather than the card (#1632).
  defp commit_id(value) when is_binary(value),
    do: if(Regex.match?(~r/\A[0-9a-fA-F]{4,64}\z/, value), do: value)

  defp commit_id(_value), do: nil

  defp pool(value) when is_binary(value),
    do: if(Regex.match?(Slipdock.Runners.Runner.name_format(), value), do: value)

  defp pool(_value), do: nil

  defp pr_url(value) when is_binary(value),
    do: if(Regex.match?(~r{\Ahttps?://[^\s/]+/\S+\z}, value), do: String.slice(value, 0, 500))

  defp pr_url(_value), do: nil

  defp profile(value), do: if(Slipdock.Profiles.name?(value), do: value)

  # Where a card's profile came from (#2018): an unknown value, or one on a
  # card whose profile didn't come through, imports as nil.
  defp profile_source(doc) do
    if profile(doc[:profile]) &&
         Enum.member?(~w(inferred person agent rule), doc[:profile_source]),
       do: doc[:profile_source]
  end

  # A board's human tiers (#1952): kept if they read, else the defaults.
  defp profile_tiers(tiers) when is_map(tiers) do
    case Slipdock.Profiles.merge_tiers(%{}, tiers) do
      {:ok, map} -> map
      {:error, _} -> %{}
    end
  end

  defp profile_tiers(_tiers), do: %{}

  # A suite result the card would refuse is dropped rather than the card (#1623).
  defp suite(%{} = suite) do
    suite = Map.new(suite, fn {k, v} -> {to_string(k), v} end)

    if Enum.member?(["passed", "failed"], suite["result"]),
      do: Map.take(suite, ~w(result passed failed))
  end

  defp suite(_value), do: nil

  defp insert(%module{} = struct, attrs, what) do
    case struct |> module.changeset(attrs) |> Repo.insert(mode: :savepoint) do
      {:ok, row} -> row
      {:error, changeset} -> skip("#{what} was left out: #{errors(changeset)}.")
    end
  end

  # The skipped rows of one import, gathered in the process doing it rather
  # than threaded through every insert. `import/3` sets and clears it.
  defp skip(message) do
    Process.put(@skips, [message | Process.get(@skips, [])])
    nil
  end

  defp errors(changeset), do: Slipdock.ChangesetErrors.message(changeset)

  defp named(kind, name) when is_binary(name) and name != "", do: "The #{kind} “#{name}”"
  defp named(kind, _), do: "A #{kind}"

  # Agentic Building (#2011) as exported; an export from before it is on
  # where any of its settings is set, as the migration did.
  defp put_agentic(attrs, doc) do
    on =
      case doc[:agentic_building] do
        on when is_boolean(on) -> on
        _ -> Slipdock.AgenticBuilding.live_rules(struct(Board, attrs)) != []
      end

    Map.put(attrs, :agentic_building, on)
  end

  # A board's not-shipped minutes (#2819): 0 to a week, else the default.
  defp not_shipped_minutes(n) when is_integer(n) and n >= 0, do: min(n, 10_080)
  defp not_shipped_minutes(_), do: 20

  defp insert_board(user, doc, parent_card_id, root_id, opts) do
    wanted = doc[:code]
    code = free_code(wanted, doc[:name])

    board =
      insert(
        %Board{
          archived_at: if(doc[:archived] && opts[:keep_archived] != false, do: now()),
          parent_card_id: parent_card_id,
          root_id: root_id,
          owner_id: user.id
        },
        %{
          name: doc[:name] || "Imported board",
          code: code,
          # A shortcut is one or two characters and unique across the server,
          # so it cannot travel: the importing person picks their own.
          shortcut: nil,
          description: doc[:description],
          color: doc[:color] || "indigo",
          vote_budget: doc[:vote_budget] || 10,
          vote_max: doc[:vote_max] || 5,
          add_card: bool(doc[:add_card], true),
          add_page: bool(doc[:add_page], true),
          add_document: bool(doc[:add_document], true),
          page_card_features: bool(doc[:page_card_features], true),
          default_view:
            if(Enum.member?(Board.default_views(), doc[:default_view]), do: doc[:default_view]),
          simple: bool(doc[:simple], false),
          show_pulse: bool(doc[:show_pulse], false),
          in_glance: bool(doc[:in_glance], true),
          close_on_complete: bool(doc[:close_on_complete], false),
          editors_may_share: bool(doc[:editors_may_share], false),
          waiting_unowned: bool(doc[:waiting_unowned], false),
          delivery_metrics: bool(doc[:delivery_metrics], false),
          # The changeset starts the board's `delivery_metrics_since` at the
          # import, so nothing the copy merged before it is not shipped (#2819).
          not_shipped_minutes: not_shipped_minutes(doc[:not_shipped_minutes]),
          card_ref_pattern: if(is_binary(doc[:card_ref_pattern]), do: doc[:card_ref_pattern]),
          incident_tag: if(is_binary(doc[:incident_tag]), do: doc[:incident_tag]),
          hotfix_window_hours:
            if(is_integer(doc[:hotfix_window_hours]), do: doc[:hotfix_window_hours], else: 24),
          automation_wip: bool(doc[:automation_wip], false),
          job_log_hours: hours(doc[:job_log_hours], 24),
          failure_log_hours: hours(doc[:failure_log_hours], 168),
          # Cut to fit rather than lose the board over them (#1212).
          handoff_label: text_upto(doc[:handoff_label], Board.handoff_limits().label),
          handoff_prompt: text_upto(doc[:handoff_prompt], Board.handoff_limits().prompt),
          bar_required: bool(doc[:bar_required], false),
          profiles: bool(doc[:profiles], false),
          profile_tiers: profile_tiers(doc[:profile_tiers]),
          evidence_required: bool(doc[:evidence_required], false),
          verify_work: bool(doc[:verify_work], false),
          verify_pool: pool(doc[:verify_pool]),
          verify_live: bool(doc[:verify_live], false),
          # pull_request only with verification on, as the changeset asks.
          ship_via:
            if(doc[:ship_via] == "pull_request" and bool(doc[:verify_work], false),
              do: "pull_request",
              else: "push"
            ),
          kind: if(Enum.member?(Board.kinds(), doc[:kind]), do: doc[:kind])
        }
        |> put_agentic(doc)
        |> Map.merge(release_settings(doc, root_id))
        |> Map.merge(backpressure_settings(doc, root_id))
        |> Map.merge(sensitivity_setting(doc, root_id)),
        named("board", doc[:name]) <> if(root_id, do: ", and everything on it,", else: "")
      )

    {board, board != nil and not Enum.member?([nil, ""], wanted) and code != wanted}
  end

  defp insert_columns!(board, doc) do
    doc
    |> rows(:lists)
    |> Enum.with_index()
    |> Enum.reduce(%{}, fn {list, index}, acc ->
      column =
        insert(
          %Column{board_id: board.id},
          %{
            name: list[:name] || "List #{index + 1}",
            position: list[:position] || index,
            wip_limit: list[:wip_limit],
            show_age: list[:show_age] != false,
            show_images: list[:show_images] != false,
            color: list[:color],
            category: list[:category],
            horizon_from: date(list[:horizon_from]),
            horizon_to: date(list[:horizon_to]),
            horizon_unit: list[:horizon_unit],
            # How the list draws its cards is a nicety: one this server does
            # not know is dropped rather than costing the list its cards.
            sort_by: known(list[:sort_by], Slipdock.ListOrder.sort_keys()),
            sort_dir: known(list[:sort_dir], Slipdock.ListOrder.dir_keys()),
            group_by: known(list[:group_by], Slipdock.ListOrder.group_keys())
          },
          named("list", list[:name]) <> ", and the cards on it,"
        )

      if column, do: Map.put(acc, list[:ref], column.id), else: acc
    end)
  end

  defp insert_tags!(root, tags) do
    Enum.reduce(tags, %{}, fn tag, acc ->
      inserted =
        insert(
          %Tag{},
          %{board_id: root.id, name: tag[:name], color: tag[:color] || "slate"},
          named("tag", tag[:name])
        )

      if inserted, do: Map.put(acc, tag[:ref], inserted.id), else: acc
    end)
  end

  defp insert_fields!(root, fields) do
    fields
    |> Enum.with_index()
    |> Enum.reduce(%{}, fn {field, index}, acc ->
      inserted =
        insert(
          %FieldDefinition{board_id: root.id},
          %{
            name: field[:name],
            key: field[:key],
            kind: field[:kind],
            position: field[:position] || index,
            options: field[:options] || [],
            config: field[:config] || %{},
            sum: bool(field[:sum], false)
          },
          named("field", field[:name])
        )

      if inserted, do: Map.put(acc, field[:ref], inserted), else: acc
    end)
  end

  defp insert_folders!(folders, ids) do
    # Parents first, so a nested folder has somewhere to hang. The document
    # writes them in position order, which is not necessarily parent order, so
    # walk down from the top-level ones: one insert each, and a folder whose
    # parent never arrives — or that is its own ancestor — is never reached.
    children = Enum.group_by(folders, &(&1[:parent] || nil))
    insert_folder_level!(Map.get(children, nil, []), nil, children, ids, %{})
  end

  defp insert_folder_level!(level, parent_id, children, ids, acc) do
    Enum.reduce(level, acc, fn folder, acc ->
      board_id = ids.boards[folder[:board]]

      inserted =
        cond do
          Map.has_key?(acc, folder[:ref]) ->
            nil

          is_nil(board_id) ->
            skip("#{named("folder", folder[:name])} was left out: its board is not in the file.")

          true ->
            insert(
              %Folder{board_id: board_id},
              %{
                name: folder[:name],
                slug: folder[:slug],
                position: folder[:position] || 0,
                parent_id: parent_id,
                icon: dress(folder[:icon], Slipdock.Wiki.Icons.names()),
                color: dress(folder[:color], Slipdock.Palette.names())
              },
              named("folder", folder[:name])
            )
        end

      if inserted do
        acc = Map.put(acc, folder[:ref], inserted.id)
        insert_folder_level!(Map.get(children, folder[:ref], []), inserted.id, children, ids, acc)
      else
        acc
      end
    end)
  end

  # The person importing, with no door named: an import arrives from the web
  # and the API alike, and its rows say who rather than guess how.
  defp imported_by(user), do: %{Slipdock.Actor.unknown() | user_id: user && user.id}

  defp insert_card!(user, board, doc, ids) do
    assignee_ids = Refs.assignee_ids_for(doc, user)

    card =
      insert(
        # The list on the struct: `Card.changeset/2` doesn't cast it, so that
        # nothing but a move changes it.
        # Nor the moment its bar locked (#1631): only work starting does that.
        %Card{
          archived_at: if(doc[:archived], do: now()),
          column_id: ids.columns[doc[:list]],
          bar_locked_at: second(datetime(doc[:bar_locked_at])),
          # Where its profile came from (#2020): not cast, as on `Card`.
          profile_source: profile_source(doc),
          # An imported card came from the import (#2778).
          origin: "import"
        },
        %{
          board_id: board.id,
          title: doc[:title] || "Untitled",
          description: doc[:description],
          position: doc[:position] || 0,
          priority: doc[:priority] || "none",
          flags: doc[:flags] || [],
          start_date: date(doc[:start_date]),
          due_date: date(doc[:due_date]),
          date_precision: doc[:date_precision] || "day",
          completed: bool(doc[:completed], false),
          percent_complete: doc[:percent_complete],
          time_spent: minutes(doc[:time_spent]),
          time_estimate: minutes(doc[:time_estimate]),
          time_unit:
            if(Enum.member?(Slipdock.TimeTracking.unit_keys(), doc[:time_unit]),
              do: doc[:time_unit],
              else: Slipdock.TimeTracking.default_unit()
            ),
          color: doc[:color],
          border_top: dress(doc[:border_top], Slipdock.Palette.names()),
          border_right: dress(doc[:border_right], Slipdock.Palette.names()),
          border_bottom: dress(doc[:border_bottom], Slipdock.Palette.names()),
          border_left: dress(doc[:border_left], Slipdock.Palette.names()),
          assignee_id: List.first(assignee_ids),
          bar: text_upto(doc[:bar], Card.bar_length()),
          evidence: text_upto(doc[:evidence], Card.bar_length()),
          evidence_commit: commit_id(doc[:evidence_commit]),
          evidence_branch: text_upto(doc[:evidence_branch], 200),
          evidence_tests: if(is_list(doc[:evidence_tests]), do: doc[:evidence_tests]),
          evidence_suite: suite(doc[:evidence_suite]),
          evidence_pr: pr_url(doc[:evidence_pr]),
          evidence_no_code: text_upto(doc[:evidence_no_code], 1000),
          # A profile the card would refuse is dropped rather than the card.
          profile: profile(doc[:profile]),
          release_when_done: bool(doc[:release_when_done], false),
          paths: if(is_list(doc[:paths]), do: doc[:paths], else: [])
        },
        named("card", doc[:title])
      )

    if card do
      Repo.insert_all(
        "card_assignees",
        Enum.map(assignee_ids, &[card_id: card.id, user_id: &1])
      )

      tag_ids = doc |> rows(:tags) |> Enum.map(&ids.tags[&1]) |> Enum.reject(&is_nil/1)

      Repo.insert_all("card_tags", Enum.map(Enum.uniq(tag_ids), &[card_id: card.id, tag_id: &1]))

      if column = card.column_id && Repo.get(Column, card.column_id),
        do: Slipdock.Boards.Moves.record_move(card, "created", nil, column, imported_by(user))

      insert_attached!(user, [card_id: card.id], doc, ids)
      insert_handoffs!(user, card, doc)
      insert_waits!(user, card, doc)
      insert_recurrence!(user, card, doc, ids)
      insert_snooze!(user, card, doc)
    end

    card
  end

  # A page's code is globally unique on a server ("W-31" resolves with no board
  # behind it), so an imported page cannot keep the one it arrived with. It
  # gets a fresh code and a fresh per-board number, and `Refs.remap_page_links!/2`
  # then rewrites `[[W-31]]` inside the imported bodies so the wiki that comes
  # out the other side still links to itself.
  defp insert_pages!(user, pages, ids) do
    pages
    |> Enum.with_index(1)
    |> Enum.reduce(%{}, fn {doc, index}, acc ->
      board_id = ids.boards[doc[:board]]

      page =
        if is_nil(board_id) do
          skip("#{named("page", doc[:title])} was left out: its board is not in the file.")
        else
          insert(
            %Page{
              board_id: board_id,
              column_id: doc[:list] && ids.columns[doc[:list]],
              code: Refs.fresh_page_code(),
              number: Refs.fresh_page_number(board_id),
              board_position: doc[:board_position] || 0,
              archived_at: if(doc[:archived], do: now()),
              created_by_id: user.id,
              # The changeset hashes a body that changes, and "" does not.
              content_hash: Page.hash(if(is_binary(doc[:body]), do: doc[:body], else: ""))
            },
            %{
              title: doc[:title] || "Untitled",
              slug: doc[:slug] || "page-#{index}",
              body: doc[:body] || "",
              summary: doc[:summary],
              position: doc[:position] || 0,
              status: doc[:status] || "published",
              template: bool(doc[:template], false),
              folder_id: doc[:folder] && ids.folders[doc[:folder]],
              priority: doc[:priority] || "none",
              flags: doc[:flags] || [],
              start_date: date(doc[:start_date]),
              due_date: date(doc[:due_date]),
              date_precision: doc[:date_precision] || "day",
              completed: bool(doc[:completed], false),
              percent_complete: doc[:percent_complete],
              color: doc[:color],
              icon: dress(doc[:icon], Slipdock.Wiki.Icons.names()),
              assignee_id: Refs.user_id_for(doc[:assignee], user)
            },
            named("page", doc[:title])
          )
        end

      if page do
        insert_attached!(user, [page_id: page.id], doc, ids)
        Map.put(acc, doc[:ref], page.id)
      else
        acc
      end
    end)
  end

  # Checklists, comments, status updates, web links and field values: the same
  # five for a card and for a page, which is why they take an owner.
  defp insert_attached!(user, owner, doc, ids) do
    owner = Map.new(owner)
    on = fn what -> "#{what} on “#{doc[:title] || "Untitled"}”" end

    for {item, index} <- Enum.with_index(rows(doc, :checklist)) do
      insert(
        %ChecklistItem{},
        Map.merge(owner, %{
          text: item[:text],
          done: bool(item[:done], false),
          position: item[:position] || index
        }),
        on.("A checklist item")
      )
    end

    for comment <- rows(doc, :comments) do
      insert(%Comment{}, Map.put(owner, :body, comment[:body]), on.("A comment"))
    end

    # A status update is signed, and the signature is the importer's: a
    # document cannot put words in somebody else's name (they would turn up in
    # that person's own account export). Who wrote it goes into the text, as
    # the Trello importer does with comments.
    for update <- rows(doc, :status_updates) do
      insert(
        %StatusUpdate{user_id: user.id},
        Map.merge(owner, %{
          health: update[:health],
          body: Refs.signed(update[:body], update[:author], user)
        }),
        on.("A status update")
      )
    end

    for url <- rows(doc, :urls) do
      insert(
        %CardUrl{},
        Map.merge(owner, %{url: url[:url], title: url[:title]}),
        on.("A link")
      )
    end

    # A value is held to its field's kind as a form's would be (#3613): a
    # URL field's text must be an http(s) link, else the row is left out.
    for value <- rows(doc, :fields), field = ids.fields[value[:field]] do
      insert_field_value(owner, field, value, on.("A field value"))
    end

    :ok
  end

  defp insert_field_value(owner, field, value, what) do
    attrs = %{
      number: value[:number],
      text: value[:text],
      date: date(value[:date]),
      option: value[:option],
      # A choice holding several (#3611); a document from before it has none.
      options: with([] <- strings(value[:options]), do: nil)
    }

    case Slipdock.Fields.check_stored(field, attrs) do
      :ok -> insert(%FieldValue{}, Map.merge(owner, Map.put(attrs, :field_id, field.id)), what)
      {:error, message} -> skip("#{what} was left out: #{message}")
    end
  end

  # A card's handoffs in the order written, so the last is its handoff. Signed
  # by the importer, as a status update is, with the author in the note; a
  # row with no next step is a clear and stays one.
  defp insert_handoffs!(user, card, doc) do
    for handoff <- rows(doc, :handoffs) do
      attrs = %{
        next_step: handoff[:next_step],
        body: Refs.signed(handoff[:body], handoff[:author], user),
        via: handoff[:via]
      }

      row = %Handoff{card_id: card.id, user_id: user.id}

      changeset =
        if Enum.member?([nil, ""], handoff[:next_step]),
          do: Handoff.clear_changeset(row, attrs),
          else: Handoff.changeset(row, attrs)

      case Repo.insert(changeset, mode: :savepoint) do
        {:ok, _} -> :ok
        {:error, cs} -> skip("A handoff on “#{doc[:title]}” was left out: #{errors(cs)}.")
      end
    end
  end

  # A card's waits, open and closed (#1114). Nobody's job is running here,
  # so none comes with a job (KTD4); the people are as for an assignee —
  # the importer, or nobody. An open wait whose card already has one is
  # left out, which the one-open index decides.
  defp insert_waits!(user, card, doc) do
    for w <- rows(doc, :waits) do
      reason = if Enum.member?(Wait.close_reasons(), w[:close_reason]), do: w[:close_reason]
      closed_at = second(datetime(w[:closed_at])) || if(reason, do: now())

      row = %Wait{
        card_id: card.id,
        opened_by_id: Refs.user_id_for(w[:opened_by], user),
        kind: w[:kind],
        via: w[:via],
        agent: w[:agent],
        set_flag: bool(w[:set_flag], false),
        inserted_at: second(datetime(w[:opened_at])) || now(),
        closed_at: closed_at,
        closed_by_id: Refs.user_id_for(w[:closed_by], user),
        close_reason: if(closed_at, do: reason || "withdrawn"),
        answer: w[:answer],
        answers: strings(w[:answers]),
        choice: if(is_integer(w[:choice]), do: w[:choice])
      }

      changeset =
        Wait.changeset(row, %{
          needs: w[:needs],
          choices: if(is_list(w[:choices]), do: Enum.map(w[:choices], &to_string/1), else: []),
          # A series (#1220); an older export has none.
          questions: strings(w[:questions]),
          on_user_id: Refs.user_id_for(w[:on], user)
        })

      case Repo.insert(changeset, mode: :savepoint) do
        {:ok, _} -> :ok
        {:error, cs} -> skip("A wait on “#{doc[:title]}” was left out: #{errors(cs)}.")
      end
    end
  end

  defp strings(list) when is_list(list), do: Enum.map(list, &to_string/1)
  defp strings(_), do: []

  # A recurring card's series, carrying on from where the export left it: the
  # next occurrence is made at its time on this server's clock. One that
  # doesn't read (a rule this server can't parse, say) is left out, and the
  # card is imported as a card that doesn't repeat.
  # A snooze that is still ahead comes back as it was; one that has run out
  # by now would only wake at once, so the card arrives awake instead.
  defp insert_snooze!(user, card, doc) do
    with %{} = snooze <- doc[:snooze],
         %DateTime{} = until <- datetime(snooze[:until]),
         true <- DateTime.compare(until, DateTime.utc_now()) == :gt,
         false <- card.completed do
      Repo.update_all(from(c in Card, where: c.id == ^card.id),
        set: [
          snoozed_until: DateTime.truncate(until, :second),
          snoozed_at: (datetime(snooze[:at]) || now()) |> DateTime.truncate(:second),
          snoozed_by_id: Refs.user_id_for(snooze[:by], user),
          snooze_note: snooze[:note] && String.slice(to_string(snooze[:note]), 0, 280),
          snooze_notify: bool(snooze[:notify], false),
          snooze_wake_on_activity: bool(snooze[:wake_on_activity], true)
        ]
      )
    end

    :ok
  end

  defp datetime(%DateTime{} = dt), do: dt

  defp datetime(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, dt, _} -> dt
      _ -> nil
    end
  end

  defp datetime(_), do: nil

  defp second(nil), do: nil
  defp second(%DateTime{} = dt), do: DateTime.truncate(dt, :second)

  defp insert_recurrence!(user, card, doc, ids) do
    case doc[:recurrence] do
      %{} = r ->
        attrs = %{
          rule: r[:rule],
          starts_on: r[:starts_on],
          create_at: import_time(r[:at]),
          timezone: r[:timezone],
          lead_days: r[:lead_days] || 0,
          column_id: r[:list] && ids.columns[r[:list]],
          on_missed: r[:on_missed] || "bump",
          ends: r[:ends] || "never",
          ends_on: r[:ends_on],
          count: r[:count],
          paused: r[:paused] == true
        }

        changeset =
          %Slipdock.Recurrence.Series{card_id: card.id, created_by_id: user.id}
          |> Slipdock.Recurrence.Series.changeset(attrs)
          |> Ecto.Changeset.cast(%{made: r[:made], next_on: r[:next_on]}, [:made, :next_on])
          |> then(fn cs ->
            if r[:ended] == true,
              do: Ecto.Changeset.put_change(cs, :ended_at, DateTime.utc_now(:second)),
              else: cs
          end)

        with {:ok, series} <- Repo.insert(changeset, mode: :savepoint) do
          series |> Slipdock.Recurrence.reschedule() |> Repo.update!()

          from(c in Card, where: c.id == ^card.id)
          |> Repo.update_all(set: [series_id: series.id])
        else
          {:error, cs} ->
            skip("“#{doc[:title]}” was imported without repeating: #{errors(cs)}.")
        end

      _ ->
        :ok
    end
  end

  defp import_time(text) when is_binary(text) do
    case Time.from_iso8601(if String.length(text) == 5, do: text <> ":00", else: text) do
      {:ok, t} -> t
      _ -> ~T[07:00:00]
    end
  end

  defp import_time(_), do: ~T[07:00:00]

  # Dependencies and links point at other cards, so they wait until every card
  # in the tree exists. A dependency gets the same checks as one made by
  # hand — not on itself, not round in a circle — because a cycle is a board
  # on which nothing can ever become ready. It may join two boards of the
  # file; one whose other end is not in the file at all is left out and
  # counted. Every card here is new, so the graph to check against is the one
  # this file builds.
  defp link_cards!(cards, ids) do
    by_ref = Map.new(cards, &{&1[:ref], &1})

    dangling =
      for doc <- cards,
          ids.cards[doc[:ref]],
          ref <- rows(doc, :blocked_by),
          is_nil(ids.cards[ref]),
          reduce: 0,
          do: (n -> n + 1)

    if dangling > 0 do
      skip(
        "#{dangling} #{if dangling == 1, do: "dependency was", else: "dependencies were"} " <>
          "left out: the card at the other end is not in this file."
      )
    end

    Enum.reduce(cards, %{}, fn doc, blocks ->
      blocked_id = ids.cards[doc[:ref]]

      blocks =
        Enum.reduce(rows(doc, :blocked_by), blocks, fn ref, blocks ->
          blocker_id = ids.cards[ref]

          case blocked_id && blocker_id && Refs.dependency_refusal(doc, by_ref[ref], blocks, ids) do
            nil ->
              blocks

            :ok ->
              Repo.insert_all(
                "card_dependencies",
                [[blocked_id: blocked_id, blocker_id: blocker_id]],
                on_conflict: :nothing
              )

              Map.update(blocks, blocker_id, [blocked_id], &[blocked_id | &1])

            {:refused, why} ->
              skip("A dependency of #{named("card", doc[:title])} was left out: #{why}.")
              blocks
          end
        end)

      for link <- rows(doc, :links), blocked_id, to_id = ids.cards[link[:to]] do
        insert(
          %CardLink{from_id: blocked_id, to_id: to_id},
          %{kind: link[:kind]},
          "A link from #{named("card", doc[:title])}"
        )
      end

      blocks
    end)

    :ok
  end

  defp insert_milestones!(root, milestones, ids) do
    for milestone <- milestones do
      insert(
        %Milestone{board_id: root.id},
        %{
          name: milestone[:name],
          date: date(milestone[:date]),
          color: milestone[:color],
          card_id: milestone[:card] && ids.cards[milestone[:card]]
        },
        named("milestone", milestone[:name])
      )
    end

    :ok
  end

  defp insert_saved_views!(root, views) do
    for view <- views do
      # Not the public token: a share link that worked on the server this came
      # from must not start working here as well.
      insert(
        %SavedView{},
        %{board_id: root.id, name: view[:name], config: view[:config] || %{}},
        named("saved view", view[:name])
      )
    end

    :ok
  end

  ## In: the small decisions -----------------------------------------------------

  # A board's code is unique per server, so an import onto a server that
  # already has "del" gets "del-2". The report says so rather than leaving
  # somebody to notice.
  defp free_code(wanted, name) do
    base = Board.sanitize_code(if is_binary(wanted), do: wanted, else: "")
    base = if base == "" and is_binary(name), do: Board.sanitize_code(name), else: base
    # A name is any length and a code is at most ten characters.
    base = base |> String.slice(0, 10) |> String.trim_trailing("-")
    base = if base == "", do: "board", else: base

    if taken?(base), do: next_free(base, 2), else: base
  end

  defp next_free(base, n) do
    # Codes are capped at ten characters, so the suffix eats into the stem
    # rather than overflowing it.
    suffix = "-#{n}"
    candidate = String.slice(base, 0, 10 - String.length(suffix)) <> suffix

    cond do
      n > 99 ->
        Board.sanitize_code("b#{System.unique_integer([:positive])}") |> String.slice(0, 10)

      taken?(candidate) ->
        next_free(base, n + 1)

      true ->
        candidate
    end
  end

  defp taken?(code), do: Repo.exists?(from(b in Board, where: b.code == ^code))

  defp merge_reports(reports) do
    empty = %{boards: [], cards: 0, pages: 0, card_ids: [], page_ids: [], skipped: []}

    Enum.reduce(reports, empty, fn report, acc ->
      %{
        boards: acc.boards ++ report.boards,
        cards: acc.cards + report.cards,
        pages: acc.pages + report.pages,
        card_ids: acc.card_ids ++ report.card_ids,
        page_ids: acc.page_ids ++ report.page_ids,
        skipped: Enum.uniq(acc.skipped ++ report.skipped)
      }
    end)
  end

  # Documents arrive as JSON with string keys, and are written here with atom
  # ones. One conversion at the door beats `doc["x"] || doc[:x]` everywhere.
  defp atomise(%{} = map) do
    Map.new(map, fn {key, value} ->
      {safe_atom(key), atomise(value)}
    end)
  end

  defp atomise(list) when is_list(list), do: Enum.map(list, &atomise/1)
  defp atomise(other), do: other

  defp safe_atom(key) when is_atom(key), do: key

  defp safe_atom(key) when is_binary(key) do
    # Only keys this module writes become atoms; anything else stays a string,
    # so a hostile document cannot fill the atom table.
    String.to_existing_atom(key)
  rescue
    ArgumentError -> key
  end

  defp bool(nil, default), do: default
  defp bool(value, _default) when is_boolean(value), do: value
  defp bool("true", _), do: true
  defp bool("false", _), do: false
  defp bool(_, default), do: default

  defp minutes(n) when is_integer(n) and n >= 0, do: n
  defp minutes(_), do: nil

  defp date(nil), do: nil
  defp date(%Date{} = date), do: date

  defp date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> date
      _ -> nil
    end
  end

  defp date(_), do: nil

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)

  # A job log time (#1872): the board's own when it is one Slipdock takes.
  # Batched releases (#2834) are the root's alone: a sub-board keeps the
  # defaults, as its changeset asks; an unknown mode or cap is the default.
  defp release_settings(doc, nil) do
    %{
      release_mode:
        if(Enum.member?(Board.release_modes(), doc[:release_mode]),
          do: doc[:release_mode],
          else: "on_merge"
        ),
      release_age_cap_hours: hours(doc[:release_age_cap_hours], nil),
      release_command: release_command(doc[:release_command])
    }
  end

  defp release_settings(_doc, _root_id), do: %{}

  # The review limit (#4947): a root board's; anything not a limit it takes
  # is off.
  defp backpressure_settings(doc, nil) do
    {trip, window} = rejection_trip(doc[:rejection_trip], doc[:rejection_window])

    %{
      review_limit: review_limit(doc[:review_limit]),
      rejection_trip: trip,
      rejection_window: window,
      # Error signals (#4941): on only when the file says so.
      error_signals: doc[:error_signals] == true
    }
  end

  defp backpressure_settings(_doc, _root_id), do: %{}

  defp review_limit(n) when is_integer(n) and n >= 0 and n <= 1000, do: n
  defp review_limit(_), do: 0

  # The rejection trip (#4948): a trip within a window it fits, else off
  # over the default window.
  defp rejection_trip(trip, window)
       when is_integer(trip) and is_integer(window) and trip >= 0 and window >= 1 and
              window <= 100 and trip <= window,
       do: {trip, window}

  defp rejection_trip(_trip, _window), do: {0, 10}

  # How carefully agents proceed (#3552): a root board's; anything not a
  # level is the default.
  defp sensitivity_setting(doc, nil) do
    level = doc[:sensitivity]

    %{
      sensitivity:
        if(Enum.member?(Slipdock.Sensitivity.levels(), level),
          do: level,
          else: Slipdock.Sensitivity.default()
        )
    }
  end

  defp sensitivity_setting(_doc, _root_id), do: %{}

  # One line, as the board's changeset asks (#2835); anything else is the
  # default.
  defp release_command(command) when is_binary(command) do
    if String.length(command) <= 500 and not String.contains?(command, ["\n", "\r", <<0>>]),
      do: command,
      else: nil
  end

  defp release_command(_command), do: nil

  defp hours(n, _default) when is_integer(n) and n >= 1 and n <= 8760, do: n
  defp hours(_, default), do: default
end

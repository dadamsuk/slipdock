defmodule SlipdockCLI.Boards do
  @moduledoc false

  # Boards, cards and everything hung off them: search and saved queries,
  # columns, tags, views, fields, milestones, templates, favourites, sprints,
  # time, dependencies, links and checklists. Both the reads and the writes.

  import SlipdockCLI.Util

  alias SlipdockCLI.HTTP
  alias SlipdockCLI.Render

  @commands ~w(guide work multiboard multiboards save-multiboard set-multiboard delete-multiboard search ask search-status saved save unsave boards board columns tags activity pulse flow quality handbook cards card swimlanes views favourites fav unfav hotkeys hotkey header table fields milestones templates add copy repeat recurring snooze wake edit set vote status handoff timeline wait waits answer new-field delete-field preset milestone delete-milestone move done undone verify accept reject flag tag check timer log tick move-check comment link unlink weblink unweblink attach attachments download detach card-front transcribe read-text attachment-text card-front blocked-by blocks archive restore delete subboard new-template delete-template new-board welcome set-board sprint sprint-add sprint-sources sprint-plan burndown velocity archive-board restore-board order-boards new-column set-column new-tag save-view update-view delete-view)

  defp card_ref?(ref), do: String.match?(ref, ~r/\A#?\d+\z/)

  @doc "The command names this module answers to; `SlipdockCLI` routes on it."
  def commands, do: @commands

  # The server's own instructions for agents; needs no token, but says more
  # with one. The short guide by default, as `get_guide` gives it: the whole
  # guide is tens of thousands of words, read by agents at the start of a
  # session. `all` is the whole of it, any other word one section by its key
  # (the short guide ends with them), all cut by the server.
  def run("guide", args, o) when length(args) <= 1 do
    section = args |> List.first("short") |> String.downcase()

    case HTTP.get("/guide", section: section) do
      # An unknown key: the server's message lists the keys there are.
      {:error, 404, %{"message" => message}} -> fail(message)
      result -> out(result, o, &IO.puts(&1["guide"]))
    end
  end

  # My work (#1118): what is waiting on you, oldest first, then the cards
  # assigned to you by when they are due — what the web page shows.
  #
  # Taking things off your own list (#2069): `--dismiss CARD` (held on its
  # cause, so a new one shows again), `--undismiss CARD`, `--dismissed` to
  # list them, `--mute BOARD` / `--unmute BOARD` for a board's tree.
  def run("work", [], o) do
    cond do
      card = o[:dismiss] ->
        HTTP.post("/work/dismissed", %{card: card}) |> out(o, &Render.work_dismissed/1)

      card = o[:undismiss] ->
        HTTP.delete("/work/dismissed/#{enc(String.trim_leading(card, "#"))}")
        |> out(o, &Render.work_undismissed/1)

      o[:dismissed] ->
        HTTP.get("/work/dismissed", board: o[:board]) |> out(o, &Render.work_dismissed_list/1)

      board = o[:mute] ->
        HTTP.post("/work/muted", %{board: board}) |> out(o, &Render.work_muted/1)

      board = o[:unmute] ->
        HTTP.delete("/work/muted/#{enc(board)}") |> out(o, &Render.work_muted/1)

      true ->
        HTTP.get("/work", board: o[:board], done: if(o[:done], do: "true"))
        |> out(o, &Render.work/1)
    end
  end

  # The multiboard overview (#1479): the top cards of lists from several
  # boards. `--list` repeats, each an id or `board/list`; with none, the view
  # last saved on the web page.
  def run("multiboard", [], o) do
    lists = Keyword.get_values(o, :list)

    HTTP.get("/multiboard",
      lists: if(lists != [], do: Enum.join(lists, ",")),
      top: o[:limit],
      by: o[:by]
    )
    |> out(o, &Render.multiboard/1)
  end

  # Saved multiboards (#1482): named views, listed on the home page among
  # the boards. A saved one is shown by id or name.
  def run("multiboard", [ref], o),
    do: HTTP.get("/multiboards/#{enc(ref)}") |> out(o, &Render.multiboard/1)

  def run("multiboards", [], o),
    do: HTTP.get("/multiboards") |> out(o, &Render.multiboards/1)

  def run("save-multiboard", words, o) when words != [] do
    lists = Keyword.get_values(o, :list)

    %{"name" => Enum.join(words, " ")}
    |> put_opt("lists", if(lists != [], do: Enum.join(lists, ",")))
    |> put_opt("top", o[:limit])
    |> put_opt("by", o[:by])
    |> put_opt("color", o[:color])
    |> then(&HTTP.post("/multiboards", &1))
    |> out(o, fn r ->
      m = r["multiboard"]
      IO.puts("saved multiboard ##{m["id"]}: #{m["name"]}  " <> Render.dim("on your home page"))
    end)
  end

  def run("set-multiboard", [ref], o) do
    lists = Keyword.get_values(o, :list)

    %{}
    |> put_opt("name", o[:name])
    |> put_opt("color", o[:color])
    |> put_opt("lists", if(lists != [], do: Enum.join(lists, ",")))
    |> put_opt("top", o[:limit])
    |> put_opt("by", o[:by])
    |> then(&HTTP.patch("/multiboards/#{enc(ref)}", &1))
    |> out(o, fn r ->
      IO.puts("updated multiboard ##{r["multiboard"]["id"]}: #{r["multiboard"]["name"]}")
    end)
  end

  def run("delete-multiboard", [ref], o) do
    HTTP.delete("/multiboards/#{enc(ref)}")
    |> out(o, fn r -> IO.puts("deleted multiboard #{r["deleted"]["name"]}") end)
  end

  # Semantic search. Everything after the command is the query, so it needs no
  # quoting: `slipdock search what did we decide about refunds`.
  def run("search", words, o) when words != [] do
    HTTP.get("/search",
      q: Enum.join(words, " "),
      board: o[:board],
      kind: o[:kind],
      folder: o[:folder],
      limit: o[:limit],
      archived: if(o[:archived], do: "true")
    )
    |> out(o, &Render.search_results(&1, full: o[:full]))
  end

  def run("ask", words, o) when words != [] do
    %{q: Enum.join(words, " ")}
    |> then(&if(o[:board], do: Map.put(&1, :board, o[:board]), else: &1))
    |> then(&HTTP.post("/ask", &1))
    |> out(o, &Render.answer/1)
  end

  def run("search-status", [], o),
    do: HTTP.get("/search/status") |> out(o, &Render.search_status/1)

  # Saved queries: the person's own, and only the question — never the answer.
  def run("saved", [], o),
    do: HTTP.get("/saved-queries", mode: saved_mode(o, nil)) |> out(o, &Render.saved_queries/1)

  def run("save", words, o) when words != [] do
    HTTP.post("/saved-queries", %{mode: saved_mode(o, "search"), q: Enum.join(words, " ")})
    |> out(o, &Render.saved_queries/1)
  end

  def run("unsave", [], o) do
    case o[:id] do
      nil -> fail("unsave needs the query's words, or --id N (see `slipdock saved`)")
      id -> HTTP.delete("/saved-queries/#{enc(id)}") |> out(o, &Render.saved_queries/1)
    end
  end

  def run("unsave", words, o) do
    HTTP.delete("/saved-queries", mode: saved_mode(o, "search"), q: Enum.join(words, " "))
    |> out(o, &Render.saved_queries/1)
  end

  # `--archived` lists the archived boards alone, `--all` lists them alongside
  # the rest; without either, archived boards are left out.
  def run("boards", [], o) do
    archived =
      cond do
        o[:all] -> "all"
        o[:archived] -> "true"
        true -> nil
      end

    HTTP.get("/boards", archived: archived, sort: o[:sort])
    |> out(o, &Render.boards(&1["boards"]))
  end

  def run("board", [ref], o),
    do:
      HTTP.get("/boards/#{enc(ref)}")
      |> out(o, fn r ->
        Render.paused(r["paused"])
        Render.board(r["board"])
      end)

  def run("columns", [ref], o),
    do: HTTP.get("/boards/#{enc(ref)}/columns") |> out(o, &Render.columns(&1["columns"]))

  def run("tags", [ref], o),
    do: HTTP.get("/boards/#{enc(ref)}/tags") |> out(o, &Render.tags(&1["tags"]))

  def run("activity", [ref], o) do
    SlipdockCLI.Op.run("activity", [ref], o)
    |> out(o, &Render.activity(&1["activity"]))
  end

  # The board's flow numbers (#1113): what is in progress and waiting, done
  # this week, how long work takes to get done, and each list's traffic.
  # The handbook (#1265): a card's suggested reading (`#123` or a number), or
  # a board's index.
  #
  # With `--paths a,b` or `--paths-from -` (one per line, as `git diff
  # --name-only` prints them), a board's rules for those paths (#1774), asked
  # @rule_paths at a time so a long diff fits in GETs a read-only token can
  # make.
  def run("handbook", [ref], o) do
    cond do
      o[:paths] || o[:paths_from] ->
        handbook_rules(ref, o)

      card_ref?(ref) ->
        HTTP.get("/cards/#{enc(String.trim_leading(ref, "#"))}")
        |> out(o, &Render.handbook_for_card(&1["card"]))

      true ->
        HTTP.get("/boards/#{enc(ref)}/handbook") |> out(o, &Render.handbook(&1))
    end
  end

  def run("pulse", [ref], o),
    do: HTTP.get("/boards/#{enc(ref)}/pulse") |> out(o, &Render.pulse(&1["pulse"]))

  # The board's flow day by day (#1186): the series the Visualise page's
  # trend charts draw, over 7, 30 or 90 days.
  def run("flow", [ref], o),
    do:
      HTTP.get("/boards/#{enc(ref)}/flow", days: o[:days])
      |> out(o, &Render.flow(&1["flow"]))

  # How well agent work goes (#1796): first-time-right, rework by area, job
  # outcomes per 100 jobs and health incidents, over --days (30 unless given).
  def run("quality", [ref], o),
    do:
      HTTP.get("/boards/#{enc(ref)}/quality", days: o[:days])
      |> out(o, &Render.quality(&1["quality"], o[:rules] == true))

  def run("cards", [ref], o) do
    completed =
      cond do
        o[:done] -> "true"
        o[:open] -> "false"
        true -> nil
      end

    HTTP.get("/boards/#{enc(ref)}/cards",
      column: o[:column],
      tag: List.first(Keyword.get_values(o, :tag)),
      priority: o[:priority],
      flag: List.first(Keyword.get_values(o, :flag)),
      q: o[:search],
      due: o[:due],
      deps: o[:deps],
      kind: List.first(kind_values(o)),
      assignee: if(o[:no_assignee], do: "none", else: o[:assignee]),
      completed: completed,
      archived:
        cond do
          o[:all] -> "all"
          o[:archived] -> "true"
          true -> nil
        end,
      snoozed: o[:snoozed],
      stuck: if(o[:stuck], do: "true"),
      driver: o[:driver],
      origin: o[:origin]
    )
    |> out(o, fn r ->
      Render.paused(r["paused"])
      Render.cards(r["cards"])
    end)
  end

  def run("card", [id], o), do: HTTP.get("/cards/#{enc(id)}") |> out(o, &Render.card(&1["card"]))

  def run("swimlanes", [ref], o) do
    HTTP.get("/boards/#{enc(ref)}/swimlanes", view_query(o))
    |> out(o, &Render.swimlanes/1)
  end

  def run("views", [ref], o),
    do: HTTP.get("/boards/#{enc(ref)}/views") |> out(o, &Render.views(&1["views"]))

  ## Favourites ---------------------------------------------------------------
  #
  # A favourite is the token holder's own: there is no way to read or set
  # anyone else's, and favouriting something changes nothing about it.

  def run("favourites", [], o),
    do: HTTP.get("/favourites") |> out(o, &Render.favourites(&1["favourites"]))

  def run("fav", args, o), do: favourite(args, o, if(o[:off], do: :off, else: :on))
  def run("unfav", args, o), do: favourite(args, o, :off)

  ## Hotkeys -----------------------------------------------------------------
  #
  # Ctrl+Shift+a digit opens a board in the web app (#1101). Like favourites,
  # the digits are the token holder's own.

  def run("hotkeys", [], o),
    do: HTTP.get("/hotkeys") |> out(o, &Render.hotkeys(&1["hotkeys"]))

  def run("hotkey", [ref, digit], o) do
    HTTP.put("/boards/#{enc(ref)}/hotkey", %{"digit" => digit})
    |> out(o, fn r ->
      case r["digit"] do
        nil -> IO.puts("board #{ref} has no hotkey now")
        d -> IO.puts("Ctrl+Shift+#{d} now opens board #{ref}")
      end
    end)
  end

  def run("hotkey", _args, _o),
    do: fail("usage: slipdock hotkey <board> <0-9|none>")

  ## Header links -----------------------------------------------------------
  #
  # Boards, and your wiki, pinned to the web app's header, left of quick add,
  # each as an icon (#1205). The token holder's own, like hotkeys.

  @header_usage "usage: slipdock header [add board <ref> --icon NAME | add wiki --icon NAME | rm <id> | move <id> left|right]"

  def run("header", [], o),
    do: HTTP.get("/header-links") |> out(o, &Render.header_links/1)

  def run("header", ["add", "board", ref], o), do: add_header(%{"board" => ref}, o)

  # Your one wiki, which nothing names. ("vault <ref>" is what it was.)
  def run("header", ["add", "wiki"], o), do: add_header(%{"wiki" => true}, o)
  def run("header", ["add", "vault", _ref], o), do: add_header(%{"wiki" => true}, o)

  def run("header", ["rm", id], o) do
    HTTP.delete("/header-links/#{enc(id)}")
    |> out(o, fn _ -> IO.puts("header link #{id} removed") end)
  end

  def run("header", ["move", id, direction], o) when direction in ["left", "right"] do
    HTTP.patch("/header-links/#{enc(id)}", %{"move" => direction})
    |> out(o, &Render.header_links/1)
  end

  def run("header", _args, _o), do: fail(@header_usage)

  def run("table", [ref], o) do
    query = view_query(o) |> Keyword.put(:cols, "none")

    query =
      if o[:group],
        do: Keyword.put(query, :rows, o[:group]),
        else: Keyword.put_new(query, :rows, "none")

    fields = if o[:fields], do: String.split(o[:fields], ",", trim: true), else: nil

    HTTP.get("/boards/#{enc(ref)}/swimlanes", query)
    |> out(o, &Render.card_table(&1, fields))
  end

  def run("fields", [ref], o),
    do: HTTP.get("/boards/#{enc(ref)}/fields") |> out(o, &Render.fields(&1["fields"]))

  def run("milestones", [ref], o),
    do: HTTP.get("/boards/#{enc(ref)}/milestones") |> out(o, &Render.milestones(&1["milestones"]))

  def run("templates", [], o),
    do: HTTP.get("/templates") |> out(o, &Render.templates(&1["templates"]))

  ## Write --------------------------------------------------------------------

  def run("add", [ref | title_words], o) when title_words != [] do
    body =
      %{
        "title" => Enum.join(title_words, " "),
        "short_name" => o[:short_name],
        "column" => o[:column],
        # `--desc -` (and `--bar -`) read the text from stdin, as `comment
        # --body -` does (#2678): a heredoc keeps its lines.
        "description" => stdin_arg(o[:desc], "--desc"),
        "priority" => o[:priority],
        "flags" => nonempty(Keyword.get_values(o, :flag)),
        "tags" => nonempty(Keyword.get_values(o, :tag)),
        "start_date" => o[:start],
        "due_date" => o[:due],
        "percent_complete" => o[:percent],
        # The bar and the paths (#1757) as edit sends them, so a planned card
        # is one write: the server checks both as it does on an update.
        "bar" => stdin_arg(o[:bar], "--bar"),
        "paths" => o[:paths],
        # What kind of change it is (#1951): docs, fix, feature, schema…
        "profile" => o[:profile],
        # Its merge asks for a release on a batched board (#4182).
        "release_when_done" => o[:release_when_done],
        # An incident (#1946): the card that shipped it, the check that missed it.
        "caused_by" => o[:caused_by],
        "missed_by" => o[:missed_by],
        # The generator filing it, from inside a runner job (#2778).
        "origin" => o[:origin],
        "time_spent" => o[:spent],
        "time_estimate" => o[:estimate],
        "time_unit" => o[:unit],
        "color" => o[:color],
        "archived" => if(o[:archived], do: true)
      }
      |> Map.merge(assignees(o))
      |> Map.merge(borders(o))
      |> compact()

    # #3361: the route and the flags come from add_card's definition; what
    # the flags say is worked out here, as it always was.
    SlipdockCLI.Op.run("add", [ref | title_words], o, [], body)
    |> out(o, &card_ok("created", &1))
  end

  def run("edit", [id], o) do
    body =
      %{
        "title" => o[:title],
        "short_name" => o[:short_name],
        "description" => stdin_arg(o[:desc], "--desc"),
        "priority" => o[:priority],
        "start_date" => if(o[:no_start], do: nil, else: o[:start]),
        "due_date" => if(o[:no_due], do: nil, else: o[:due]),
        "percent_complete" => if(o[:no_percent], do: nil, else: o[:percent]),
        "bar" => stdin_arg(o[:bar], "--bar"),
        # The files its work touches (#1628): globs, split by the server.
        "paths" => o[:paths],
        # Its profile (#1951); --no-profile (or "") clears it.
        "profile" => profile_arg(o),
        # --release-when-done, or --no-release-when-done (false) to clear it (#4182).
        "release_when_done" => o[:release_when_done],
        "caused_by" => o[:caused_by],
        "missed_by" => o[:missed_by],
        "time_spent" => o[:spent],
        "time_estimate" => o[:estimate],
        "time_unit" => o[:unit],
        "log_time" => o[:log],
        "color" => if(o[:no_color], do: nil, else: o[:color]),
        "column" => o[:column],
        "add_assignees" => nonempty(Keyword.get_values(o, :add_assignee)),
        "remove_assignees" => nonempty(Keyword.get_values(o, :remove_assignee))
      }
      |> Map.merge(if(o[:no_assignee], do: %{}, else: assignees(o)))
      |> Map.merge(borders(o))
      |> compact()
      |> then(fn b -> if o[:no_start], do: Map.put(b, "start_date", nil), else: b end)
      |> then(fn b -> if o[:no_due], do: Map.put(b, "due_date", nil), else: b end)
      |> then(fn b -> if o[:no_percent], do: Map.put(b, "percent_complete", nil), else: b end)
      |> then(fn b -> if o[:no_color], do: Map.put(b, "color", nil), else: b end)
      |> then(fn b -> if o[:no_spent], do: Map.put(b, "time_spent", nil), else: b end)
      |> then(fn b -> if o[:no_estimate], do: Map.put(b, "time_estimate", nil), else: b end)
      |> then(fn b -> if o[:no_assignee], do: Map.put(b, "assignee", ""), else: b end)
      |> incident_clears(o)

    if body == %{}, do: fail("nothing to change — pass at least one option (see --help)")

    # #3361: the route and the flags come from edit_card's definition.
    SlipdockCLI.Op.run("edit", [id], o, [], body) |> out(o, &card_ok("updated", &1))
  end

  def run("set", [id | pairs], o) when pairs != [] do
    fields =
      Map.new(pairs, fn pair ->
        case String.split(pair, "=", parts: 2) do
          [key, value] -> {String.trim(key), value}
          _ -> fail("expected key=value, got #{pair}")
        end
      end)

    SlipdockCLI.Op.run("set", [id], o, [], %{"fields" => fields})
    |> out(o, &card_ok("updated", &1))
  end

  def run("vote", [id, n], o) do
    HTTP.post(item_path(id, "/vote"), %{"count" => n})
    |> out(o, fn r ->
      subject = r["card"] || r["page"]

      name =
        (r["card"] && Render.card_line(subject, true)) || "#{subject["code"]} #{subject["title"]}"

      IO.puts("you have #{r["my_votes"]} on " <> name)
    end)
  end

  # The note as words (one line), or --body/--file, - for stdin, which keep
  # its line breaks (#2700), as `comment` does.
  def run("status", [id, health | words], o) do
    HTTP.post(item_path(id, "/status"), %{"health" => health, "body" => status_note(words, o)})
    |> out(o, &card_ok("reported #{health} on", &1))
  end

  # A card's timeline (#1131): the lists it sat in, its waits and its jobs.
  def run("timeline", [id], o),
    do: HTTP.get("/cards/#{enc(id)}/timeline") |> out(o, &Render.timeline/1)

  # Where a card was left (W-1804): with --next (or --clear) it writes the
  # handoff, --delete deletes the current one (#1214), and with none of them
  # it shows the current one and its history.
  def run("handoff", [id], o) do
    cond do
      o[:delete] && (o[:next] || o[:clear]) ->
        fail("--delete deletes the current handoff: leave off --next and --clear")

      o[:delete] ->
        SlipdockCLI.Op.run("handoff", [id], o)
        |> out(o, &handoff_deleted(id, &1))

      o[:clear] ->
        SlipdockCLI.Op.run("handoff", [id], o)
        |> out(o, fn _ -> IO.puts("cleared the handoff on ##{id}") end)

      o[:next] ->
        SlipdockCLI.Op.run("handoff", [id], o, body: handoff_body(o))
        |> out(o, fn r -> IO.puts("left a handoff on ##{id}: #{r["handoff"]["next_step"]}") end)

      o[:body] || o[:file] ->
        fail("a handoff needs --next \"the one next step\"")

      true ->
        HTTP.get("/cards/#{enc(id)}/handoff") |> out(o, &Render.handoff_history/1)
    end
  end

  def run("new-field", [ref | words], o) when words != [] do
    options =
      (o[:options] || "")
      |> String.split(",", trim: true)
      |> Enum.map(fn item ->
        case String.split(item, "=", parts: 2) do
          [label, weight] -> %{"label" => String.trim(label), "weight" => String.trim(weight)}
          [label] -> %{"label" => String.trim(label)}
        end
      end)

    body =
      %{
        "name" => Enum.join(words, " "),
        "kind" => o[:kind] || "number",
        "sum" => o[:sum] || false,
        "show_on_cards" => o[:on_cards] || false,
        "options" => options,
        "config" =>
          cond do
            o[:formula] -> %{"mode" => "expression", "expression" => o[:formula]}
            # A choice field each card can hold several of (#3611).
            o[:several] -> %{"several" => true}
            true -> %{}
          end
      }

    HTTP.post("/boards/#{enc(ref)}/fields", body)
    |> out(o, fn r -> IO.puts("added field " <> Render.field_line(r["field"])) end)
  end

  def run("delete-field", [ref, field], o) do
    HTTP.delete("/boards/#{enc(ref)}/fields/#{enc(field)}")
    |> out(o, fn _ -> IO.puts("deleted") end)
  end

  def run("preset", [ref, key], o) do
    HTTP.post("/boards/#{enc(ref)}/presets/#{enc(key)}", %{})
    |> out(o, fn r -> Render.fields(r["fields"]) end)
  end

  def run("milestone", [ref | words], o) when words != [] do
    unless o[:date], do: fail("--date YYYY-MM-DD is required")

    HTTP.post("/boards/#{enc(ref)}/milestones", %{
      "name" => Enum.join(words, " "),
      "date" => o[:date],
      "color" => o[:color]
    })
    |> out(o, fn r ->
      IO.puts("added milestone #{r["milestone"]["name"]} on #{r["milestone"]["date"]}")
    end)
  end

  def run("delete-milestone", [ref, id], o) do
    HTTP.delete("/boards/#{enc(ref)}/milestones/#{enc(id)}")
    |> out(o, fn _ -> IO.puts("deleted") end)
  end

  # #3185: the request comes from the server's definition of move_card
  # (`SlipdockCLI.Op`, `priv/ops.json`); what it prints stays here. Another
  # board: the card goes with its subcards, its tags travel by name, and
  # custom fields survive only where the other board has the same one.
  def run("move", [_id | column_words] = words, o) when column_words != [] do
    SlipdockCLI.Op.run("move", words, o)
    |> out(o, fn r ->
      card_ok("moved", r)
      if r["moved"], do: note_losses(r["moved"])
    end)
  end

  def run("done", ids, o) when ids != [] do
    # What was checked, on a board that asks for it (#1632).
    body =
      %{
        "completed" => true,
        # `--evidence -` reads it from stdin, once for every id (#1966).
        "evidence" => stdin_arg(o[:evidence], "--evidence"),
        "evidence_commit" => o[:evidence_commit],
        "evidence_branch" => o[:branch],
        "evidence_tests" => o[:tests] && split_list(o[:tests]),
        "evidence_suite" => o[:suite] && suite(o[:suite]),
        # The pull request the work is in (#1654).
        "evidence_pr" => o[:pr],
        # Or why it changes no code, so has no pull request (#1938).
        "evidence_no_code" => stdin_arg(o[:no_code], "--no-code")
      }
      |> Map.merge(change(o))
      |> compact()

    each(ids, o, &SlipdockCLI.Op.run("done", [&1], o, [], body), "completed")
  end

  # A card waiting for verification (#1633): accept it, or reject it with
  # the reason.
  def run("verify", [id, decision], o)
      when decision in ~w(accept reject merged agree disagree) do
    SlipdockCLI.Op.check!("verify", o)
    reason = stdin_arg(o[:reason], "--reason")

    if decision == "reject" and Enum.member?([nil, ""], reason),
      do: fail("a rejection needs its reason: --reason TEXT")

    if decision == "disagree" and Enum.member?([nil, ""], reason),
      do: fail("an audit's disagreement needs its reason: --reason TEXT")

    SlipdockCLI.Op.run("verify", [id, decision], o, reason: reason, check: verify_checks(o))
    |> out(o, &card_ok(verified_word(decision), &1))
  end

  # The same, by their own names (#1624).
  def run("accept", [id], o), do: run("verify", [id, "accept"], o)
  def run("reject", [id], o), do: run("verify", [id, "reject"], o)

  def run("verify", _, _),
    do:
      fail(
        "usage: slipdock verify <id> accept|reject|merged|agree|disagree [--reason TEXT] " <>
          "[--evidence-commit SHA] [--check PART=RESULT]"
      )

  def run("undone", ids, o) when ids != [],
    do:
      each(
        ids,
        o,
        &SlipdockCLI.Op.run("undone", [&1], o, [], %{"completed" => false}),
        "reopened"
      )

  # `--off` says which param the words go in; the request takes no flag.
  def run("flag", [id | flags], o) when flags != [] do
    key = if o[:off], do: "remove_flags", else: "add_flags"

    SlipdockCLI.Op.run("flag", [id], Keyword.delete(o, :off), [], %{key => flags})
    |> out(o, &card_ok("updated", &1))
  end

  def run("tag", [id | tags], o) when tags != [] do
    key = if o[:off], do: "remove_tags", else: "add_tags"

    SlipdockCLI.Op.run("tag", [id], Keyword.delete(o, :off), [], %{key => tags})
    |> out(o, &card_ok("updated", &1))
  end

  def run("check", [id | words], o) when words != [] do
    HTTP.post(item_path(id, "/checklist"), %{"text" => Enum.join(words, " ")})
    |> out(o, fn r ->
      IO.puts("added checklist item ##{r["item"]["id"]}: #{r["item"]["text"]}")
    end)
  end

  def run("timer", [id, action], o) when action in ~w(start stop) do
    HTTP.post("/cards/#{enc(id)}/timer", %{"action" => action})
    |> out(
      o,
      &card_ok(if(action == "start", do: "timer started on", else: "timer stopped on"), &1)
    )
  end

  def run("timer", _, _), do: fail("usage: slipdock timer <id> start|stop")

  def run("log", [id | amount], o) when amount != [] do
    SlipdockCLI.Op.run("log", [id], o, [], %{"log_time" => Enum.join(amount, " ")})
    |> out(o, &card_ok("logged time on", &1))
  end

  def run("log", _, _),
    do: fail("usage: slipdock log <id> <time>   (e.g. 45m, 1.5h, 2d, \"1h 30m\")")

  def run("tick", [item_id], o) do
    HTTP.post("/checklist/#{enc(item_id)}/toggle")
    |> out(o, fn r ->
      IO.puts(
        "item ##{r["item"]["id"]} is now #{if r["item"]["done"], do: "done", else: "not done"}: #{r["item"]["text"]}"
      )
    end)
  end

  # A new place in its checklist (#1752): before another item, or last.
  def run("move-check", [item_id], o) do
    body = if o[:before], do: %{"before" => o[:before]}, else: %{}

    HTTP.post("/checklist/#{enc(item_id)}/move", body)
    |> out(o, fn r ->
      IO.puts("moved item ##{item_id}; the checklist now reads:")

      for i <- r["items"],
          do: IO.puts("  [#{if i["done"], do: "x", else: " "}] ##{i["id"]} #{i["text"]}")
    end)
  end

  def run("move-check", _, _),
    do: fail("usage: slipdock move-check <item-id> [--before <item-id>]   (no --before: last)")

  # The text as words, or (for Markdown with line breaks) --body/--file, - for stdin.
  def run("comment", [id | words], o) when words != [] or o != [] do
    text =
      cond do
        words != [] -> Enum.join(words, " ")
        o[:body] || o[:file] -> handoff_body(o)
        true -> fail("usage: slipdock comment <id> <text>   (or --body TEXT, --file F, --body -)")
      end

    HTTP.post(item_path(id, "/comments"), %{"body" => text})
    |> out(o, fn r -> IO.puts("added comment ##{r["comment"]["id"]} to #{item_name(id)}") end)
  end

  def run("link", [id, kind | others], o) when others != [] do
    each(
      others,
      o,
      &HTTP.post("/cards/#{enc(id)}/links", %{"to" => &1, "kind" => kind}),
      "linked"
    )
  end

  def run("unlink", [id | link_ids], o) when link_ids != [] do
    each(link_ids, o, &HTTP.delete("/cards/#{enc(id)}/links/#{enc(&1)}"), "unlinked")
  end

  def run("weblink", [id, url], o) do
    HTTP.post(item_path(id, "/urls"), compact(%{"url" => url, "title" => o[:label]}))
    |> out(o, fn r ->
      IO.puts("linked #{item_name(id)} to #{r["url"]["url"]} [url ##{r["url"]["id"]}]")
    end)
  end

  def run("unweblink", [id | url_ids], o) when url_ids != [] do
    each(url_ids, o, &HTTP.delete(item_path(id, "/urls/#{enc(&1)}")), "unlinked")
  end

  # The server works out the type from the name, so every file goes as
  # octet-stream and the CLI needs no table of extensions of its own.
  def run("attach", [id | files], o) when files != [] do
    if o[:name] && length(files) > 1, do: fail("--name names one file; give one at a time")

    Enum.each(files, fn file ->
      unless File.regular?(file), do: fail("can't read #{file}")

      name = o[:name] || Path.basename(file)

      # The server checks what arrived against it (#1014) and stores nothing
      # if they differ, so a file damaged on the way fails loudly.
      fields = [{"sha256", sha256(file)}]
      fields = if o[:hide_on_card], do: fields ++ [{"hide_on_card", "true"}], else: fields
      fields = if o[:replace], do: fields ++ [{"replace", "true"}], else: fields

      HTTP.post_multipart(item_path(id, "/attachments"), fields, [
        {"file", name, "application/octet-stream", {:path, file}}
      ])
      |> out(o, fn %{"attachment" => a} = reply ->
        IO.puts("attached #{a["filename"]} to #{item_name(id)} [attachment ##{a["id"]}]")
        IO.puts("  " <> a["markdown"])

        case reply do
          %{"replaced" => [_ | _] = ids} ->
            IO.puts("  replaced " <> Enum.map_join(ids, ", ", &"attachment ##{&1}"))

          _ ->
            :ok
        end
      end)
    end)
  end

  def run("attachments", [id], o) do
    HTTP.get(item_path(id, "/attachments"))
    |> out(o, fn
      %{"attachments" => []} ->
        IO.puts("no attachments on #{item_name(id)}")

      %{"attachments" => list} ->
        Enum.each(list, &IO.puts(Render.attachment_line(&1)))
    end)
  end

  # One file's bytes, by its attachment id (#920). Saved under its own name
  # here unless --out names somewhere else, and an existing file is left alone
  # without --force; --out - writes it to stdout, for a pipe. It lands in a
  # .part file first, so a failed download never leaves half a file behind
  # or eats the one that was there.
  def run("download", [aid], o) do
    case o[:out] do
      "-" ->
        tmp =
          Path.join(System.tmp_dir!(), "slipdock-download-#{System.unique_integer([:positive])}")

        fetch_file(aid, tmp, o)
        # Raw bytes: a unicode stdout would re-encode every byte over 127.
        [encoding: was] = :io.getopts(:standard_io) |> Keyword.take([:encoding])
        :io.setopts(:standard_io, encoding: :latin1)
        File.stream!(tmp, 65_536) |> Enum.each(&IO.binwrite(:stdio, &1))
        :io.setopts(:standard_io, encoding: was)
        File.rm(tmp)

      nil ->
        a = HTTP.get("/attachments/#{enc(aid)}") |> out([], & &1) |> Map.fetch!("attachment")

        case download_dest(a["filename"], aid, o) do
          {:ok, dest} -> save_download(aid, dest, o)
          {:error, why} -> fail(why)
        end

      dest ->
        save_download(aid, dest, o)
    end
  end

  # Whether an image may be the thumbnail on its card's front; --off keeps it
  # off. Cards only: a page has no front.
  def run("card-front", [id | attachment_ids], o) when attachment_ids != [] do
    Enum.each(attachment_ids, fn aid ->
      HTTP.patch("/cards/#{enc(id)}/attachments/#{enc(aid)}", %{"hide_on_card" => o[:off] == true})
      |> out(o, fn %{"attachment" => a} ->
        where = if a["hide_on_card"], do: "kept off", else: "may show on"
        IO.puts("#{a["filename"]} [attachment ##{a["id"]}] #{where} the front of card ##{id}")
      end)
    end)
  end

  # Whether an image may be the thumbnail on its card's front; --off keeps it
  # off. Cards only: a page has no front.
  def run("card-front", [id | attachment_ids], o) when attachment_ids != [] do
    Enum.each(attachment_ids, fn aid ->
      HTTP.patch("/cards/#{enc(id)}/attachments/#{enc(aid)}", %{"hide_on_card" => o[:off] == true})
      |> out(o, fn %{"attachment" => a} ->
        where = if a["hide_on_card"], do: "kept off", else: "may show on"
        IO.puts("#{a["filename"]} [attachment ##{a["id"]}] #{where} the front of card ##{id}")
      end)
    end)
  end

  def run("read-text", [id, aid], o) do
    HTTP.post("/cards/#{enc(id)}/attachments/#{enc(aid)}/read-text", %{})
    |> out(o, fn %{"attachment" => a} ->
      IO.puts("reading #{a["filename"]} [attachment ##{a["id"]}] again")
    end)
  end

  def run("attachment-text", [aid], o) do
    HTTP.get("/attachments/#{enc(aid)}/text")
    |> out(o, fn %{"text" => read} -> print_document_text(read) end)
  end

  def run("transcribe", [id, aid], o) do
    HTTP.post("/cards/#{enc(id)}/attachments/#{enc(aid)}/transcribe", %{})
    |> out(o, fn %{"attachment" => a} ->
      if o[:wait] do
        a |> await_transcript(id) |> print_transcript()
      else
        IO.puts(
          "transcribing #{a["filename"]} [attachment ##{a["id"]}]; " <>
            "`slipdock attachments #{id}` shows when it is done, or pass --wait"
        )
      end
    end)
  end

  def run("detach", [id | attachment_ids], o) when attachment_ids != [] do
    Enum.each(attachment_ids, fn aid ->
      HTTP.delete(item_path(id, "/attachments/#{enc(aid)}"))
      |> out(o, fn _ -> IO.puts("removed attachment ##{aid} from #{item_name(id)}") end)
    end)
  end

  def run("blocked-by", [id | others], o) when others != [],
    do: dependencies(id, others, "blocked_by", o)

  def run("blocks", [id | others], o) when others != [],
    do: dependencies(id, others, "blocks", o)

  # A recurring card (W-1802): with a rule (or any option) it sets or changes
  # the series, --off stops it, --skip lets the next go, and alone it shows it.
  def run("repeat", [id | words], o) do
    rule = if words == [], do: nil, else: Enum.join(words, " ")

    attrs =
      compact(%{
        "rule" => rule,
        "at" => o[:at],
        "lead_days" => o[:lead],
        "timezone" => o[:tz],
        "on_missed" => o[:on_missed],
        "column" => o[:column],
        "paused" => if(o[:pause], do: true, else: if(o[:resume], do: false))
      })
      |> Map.merge(repeat_ends(o))

    cond do
      o[:off] ->
        HTTP.delete("/cards/#{enc(id)}/recurrence")
        |> out(o, fn _ -> IO.puts("##{id} no longer repeats") end)

      o[:skip] ->
        HTTP.post("/cards/#{enc(id)}/recurrence/skip")
        |> out(o, fn r ->
          IO.puts("skipped one: ##{id} is next due #{r["recurrence"]["next_on"]}")
        end)

      attrs == %{} ->
        HTTP.get("/cards/#{enc(id)}/recurrence") |> out(o, &Render.recurrence/1)

      true ->
        HTTP.put("/cards/#{enc(id)}/recurrence", attrs) |> out(o, &Render.recurrence/1)
    end
  end

  # Waiting on a person (#1114): `wait <id> "what you need"` opens one (on
  # anyone, or `--on` a person, with a `--choice` per answer to pick from),
  # asked from the runner job in `$SLIPDOCK_JOB_ID` unless `--job` names
  # one; `wait <id> --withdraw [--reason WHY]` withdraws it (an agent
  # withdrawing a wait it didn't open gives the reason, #2096).
  def run("wait", [id], o) do
    cond do
      o[:withdraw] ->
        HTTP.delete("/cards/#{enc(id)}/wait", withdraw_query(o))
        |> out(o, fn r -> IO.puts("withdrew the wait on ##{id}: #{r["wait"]["needs"]}") end)

      Keyword.has_key?(o, :question) ->
        open_wait(id, [], o)

      true ->
        fail(~s(say what the card needs: slipdock wait #{id} "Which region?"))
    end
  end

  def run("wait", [id | words], o) when words != [] do
    if o[:withdraw], do: fail("--withdraw takes no question")
    open_wait(id, words, o)
  end

  # `answer <id> "text"`, `answer <id> --choice N`, `--answer A` once per
  # question (#1220), or `--skip`.
  def run("answer", [id | words], o) do
    choice =
      case o[:choice] && Integer.parse(o[:choice]) do
        nil -> nil
        {n, ""} when n > 0 -> n
        _ -> fail("--choice takes the number of a choice, from 1")
      end

    body =
      if o[:skip] do
        if (words != [] or choice) || Keyword.has_key?(o, :answer),
          do: fail("--skip answers nothing: leave out the answer"),
          else: %{"skip" => true}
      else
        compact(%{
          "answer" => nonempty(Enum.join(words, " ")),
          "answers" => nonempty(Keyword.get_values(o, :answer)),
          "choice" => choice
        })
      end

    if body == %{},
      do:
        fail(
          ~s(answer in words, --choice N, --answer A per question, or --skip: slipdock answer #{id} "eu")
        )

    HTTP.post("/cards/#{enc(id)}/wait/answer", body)
    |> out(o, fn r ->
      if body["skip"],
        do: IO.puts("skipped the questions on ##{id}"),
        else: IO.puts("answered ##{id}: " <> Render.wait_answer(r["wait"]))
    end)
  end

  # `waits <id>` (#1220): every question the card has asked, and how each ended.
  def run("waits", [id], o) do
    HTTP.get("/cards/#{enc(id)}/waits") |> out(o, &Render.waits/1)
  end

  # Snooze (W-1803): `snooze <id>... <when>` hides the cards until then
  # (a date, a datetime, or tomorrow / mon / next week / in 3 days);
  # `wake <id>...` brings them back now.
  def run("snooze", args, o) do
    {ids, until} =
      case snooze_args(args) do
        {:ok, ids, until} -> {ids, until}
        {:error, message} -> fail(message)
      end

    body =
      compact(%{
        "until" => until,
        "note" => o[:note],
        "notify" => if(o[:notify], do: true)
      })

    each_card(ids, fn id ->
      HTTP.post("/cards/#{enc(id)}/snooze", body)
      |> out(o, fn r -> IO.puts("snoozed #{Render.card_line(r["card"], true)}") end)
    end)
  end

  def run("wake", ids, o) when ids != [] do
    each_card(ids, fn id ->
      HTTP.delete("/cards/#{enc(id)}/snooze")
      |> out(o, fn r -> IO.puts("woke #{Render.card_line(r["card"], true)}") end)
    end)
  end

  def run("recurring", [ref], o),
    do: HTTP.get("/boards/#{enc(ref)}/recurring") |> out(o, &Render.recurring/1)

  # A copy as the card is now (`POST /api/cards/:id/copy`): straight after
  # the original by default, or at the top or bottom of the list it goes to.
  def run("copy", [id], o) do
    at =
      cond do
        o[:top] -> "top"
        o[:bottom] -> "bottom"
        true -> nil
      end

    body =
      compact(%{"board" => o[:board], "column" => o[:column], "title" => o[:title], "at" => at})

    HTTP.post("/cards/#{enc(id)}/copy", body)
    |> out(o, fn reply ->
      card_ok("copied ##{id} to", reply)
      note_dropped_tags(reply)
    end)
  end

  # Archiving and restoring are one operation, `archive_card` (#3187).
  def run("archive", ids, o) when ids != [],
    do: each(ids, o, &SlipdockCLI.Op.run("archive", [&1], o), "archived")

  def run("restore", ids, o) when ids != [],
    do: each(ids, o, &SlipdockCLI.Op.run("restore", [&1], o, restore: true), "restored")

  def run("delete", ids, o) when ids != [] do
    Enum.each(ids, fn id ->
      SlipdockCLI.Op.run("delete", [id], o)
      |> out(o, fn _ -> IO.puts("deleted card ##{id}") end)
    end)
  end

  def run("subboard", [id], o) do
    cond do
      o[:off] ->
        HTTP.delete("/cards/#{enc(id)}/subboard")
        |> out(o, fn _ -> IO.puts("removed subcards of card ##{id}") end)

      o[:template] ->
        HTTP.post("/cards/#{enc(id)}/subboard", %{"template" => o[:template]})
        |> out(o, fn r ->
          b = r["board"]

          IO.puts(
            "card ##{id} now has sub-board ##{b["id"]} (#{Enum.map_join(b["columns"], " · ", & &1["name"])})"
          )

          IO.puts(Render.dim("open it with: slipdock board #{b["id"]}"))
        end)

      true ->
        fail(
          "pass --template <name|id> to add subcards (see `slipdock templates`) or --off to remove them"
        )
    end
  end

  def run("new-template", words, o) when words != [] do
    lists = Keyword.get_values(o, :list)
    if lists == [], do: fail("pass at least one --list \"Name[:wip[:color]]\"")

    columns = Enum.map(lists, &list_spec/1)

    body =
      compact(%{
        "name" => Enum.join(words, " "),
        "description" => stdin_arg(o[:desc], "--desc"),
        "columns" => columns
      })

    HTTP.post("/templates", body)
    |> out(o, fn r ->
      IO.puts("created template ##{r["template"]["id"]}: #{r["template"]["name"]}")
    end)
  end

  def run("delete-template", [ref], o) do
    HTTP.delete("/templates/#{enc(ref)}")
    |> out(o, fn _ -> IO.puts("deleted template #{ref}") end)
  end

  def run("new-board", words, o) when words != [] do
    body =
      compact(%{
        "name" => Enum.join(words, " "),
        "code" => o[:code],
        "shortcut" => o[:shortcut],
        "description" => stdin_arg(o[:desc], "--desc"),
        "color" => o[:color],
        "template" => o[:template],
        "lists" => o |> Keyword.get_values(:list) |> Enum.map(&list_spec/1) |> nonempty(),
        "save_template" => o[:save_template]
      })

    # #3361: the route and the flags come from new_board's definition.
    SlipdockCLI.Op.run("new-board", words, o, [], body)
    |> out(o, fn r -> IO.puts("created board ##{r["board"]["id"]}: #{r["board"]["name"]}") end)
  end

  # The tour board a first sign-in builds by itself. Here for an account that
  # archived it, or one made before the tour existed.
  def run("welcome", [], o) do
    HTTP.post("/boards/welcome", compact(%{"force" => o[:force]}))
    |> out(o, fn r ->
      board = r["board"]

      IO.puts(
        "built “#{board["name"]}” (#{board["code"]}) — open it and work down the To Do list"
      )
    end)
  end

  def run("set-board", [ref], o) do
    body =
      compact(%{
        "name" => o[:name],
        "code" => o[:code],
        "shortcut" => o[:shortcut],
        "description" => stdin_arg(o[:desc], "--desc"),
        "color" => o[:color],
        # What the foot of every list offers: --add-page / --no-add-page.
        "add_card" => o[:add_card],
        "add_page" => o[:add_page],
        "add_document" => o[:add_document],
        # The card contents under every wiki page: --no-page-card-features.
        "page_card_features" => o[:page_card_features],
        "simple" => o[:simple],
        # The pulse strip over the board's lists in the web app.
        "show_pulse" => o[:show_pulse],
        # On the At a glance page, with its sub-boards (#4754).
        "in_glance" => o[:in_glance],
        # Completing an open card closes it to the board (#3473).
        "close_on_complete" => o[:close_on_complete],
        # Editors may share its cards, pages and folders (#3558).
        "editors_may_share" => o[:editors_may_share],
        # Waiting on you lists cards in progress with nobody on them (#4373).
        "waiting_unowned" => o[:waiting_unowned],
        # WIP limits holding runner jobs and list_top sends (#1116).
        "automation_wip" => o[:automation_wip],
        # Hold new automated work while this many on the tree wait on a
        # person (#4947); 0 off. The root board's.
        "review_limit" => o[:review_limit],
        # Pause the tree's runners when N of the last M verdicts are
        # rejections (#4948); a trip of 0 off. The root board's.
        "rejection_trip" => o[:rejection_trip],
        "rejection_window" => o[:rejection_window],
        # A tracker's errors come back as cards (#4941): on|off. The root's.
        "error_signals" => error_signals(o),
        # The web app's Agentic Building item and page (#2011): on|off.
        "agentic_building" => agentic_building(o),
        # How long runner job logs stay, in hours (#1872).
        "job_log_hours" => o[:job_log_hours],
        "failure_log_hours" => o[:failure_log_hours],
        # Verified work (#1620): the bar before work starts.
        "bar_required" => o[:bar_required],
        "evidence_required" => o[:evidence_required],
        "verify_work" => o[:verify_work],
        # The runner pool pending cards go to as verify jobs (#1634); "" none.
        "verify_pool" => o[:verify_pool],
        # Rejections before the next goes to a person (#1779); 0 never.
        "verify_rejection_limit" => o[:verify_rejection_limit],
        # Audit 1 in N cards an agent accepted (#1780); 0 none.
        "verify_audit" => o[:verify_audit],
        # Verifiers run the app against the real services a change calls.
        "verify_live" => o[:verify_live],
        # A finding seen N times is drafted as a proposal (#1942); 0 never.
        "findings_propose_at" => o[:findings_propose_at],
        # An approval wait's proposal stands after this long (#2096): 4h; off.
        "wait_default_after" => o[:wait_default_after],
        # How carefully agents proceed on the tree (#3552): low, medium, high.
        "sensitivity" => o[:sensitivity],
        # How accepted work ships (#1654): push, or pull-request.
        "ship_via" => o[:ship_via] && String.replace(o[:ship_via], "-", "_"),
        # How merged work reaches production (#2834): on-merge or batched,
        # and the hours a merge may wait before it triggers a release; off.
        "release_mode" => release_mode(o[:release_mode]),
        "release_age_cap_hours" => release_age_cap(o[:release_age_cap]),
        # The command a release job runs (#2835); default or "" clears it.
        "release_command" => release_command(o[:release_command]),
        # Profiles (#1951): on infers one when an agent starts a card.
        "profiles" => o[:profiles] && on_off!(o[:profiles], "--profiles"),
        # Deploys and DORA metrics (#1134).
        "delivery_metrics" => o[:delivery_metrics],
        "incident_tag" => o[:incident_tag],
        "hotfix_window_hours" => o[:hotfix_hours],
        "not_shipped_minutes" => o[:not_shipped_minutes],
        "card_ref_pattern" => o[:card_ref_pattern],
        # What opening the board shows in the web app: wiki, table, board…
        "default_view" => o[:default_view],
        # What a handoff is called, and the AI's drafting instructions (#1212).
        "handoff_label" => o[:handoff_label],
        "handoff_prompt" => handoff_prompt(o),
        # Who else may mail the board's card addresses (#1289): the whole
        # list, comma-separated; "" clears it.
        "inbound_senders" => o[:inbound_senders],
        # The paths a person approves before a pull request changing them
        # merges (#3519): comma-separated, "default" the defaults, "" none.
        "sensitive_paths" => o[:sensitive_paths],
        # Who each kind of question goes to (#1949): --route KIND=EMAIL[,EMAIL]
        # and --no-route KIND, each repeatable.
        "wait_routes" => wait_routes(o),
        # Each profile's human tier (#1952): --profile-tier PROFILE=TIER,
        # repeatable; TIER default puts one back.
        "profile_tiers" => profile_tiers(o),
        "kind" =>
          case o[:sprints] do
            true -> "sprints"
            false -> ""
            nil -> nil
          end
      })

    if body == %{} and is_nil(o[:wiki_sort]),
      do:
        fail(
          "nothing to change — pass --name, --code, --shortcut, --desc, --color, " <>
            "--[no-]add-card / --[no-]add-page / --[no-]add-document, --[no-]sprints, --[no-]simple, --[no-]page-card-features, --[no-]show-pulse, --[no-]in-glance, --[no-]close-on-complete, --[no-]editors-may-share, --[no-]waiting-unowned, --[no-]automation-wip, --review-limit, --rejection-trip, --rejection-window, --error-signals on|off, --agentic-building on|off, --[no-]delivery-metrics, --incident-tag, --hotfix-hours, --not-shipped-minutes, --card-ref-pattern, --default-view, --handoff-label, --handoff-prompt(-file), --inbound-senders, --sensitive-paths, --wiki-sort, --[no-]bar-required, --[no-]evidence-required, --[no-]verify-work, --verify-pool, --[no-]verify-live, --ship-via, --release-mode, --release-age-cap, --release-command, --profiles on|off, --profile-tier PROFILE=TIER or --route KIND=EMAIL / --no-route KIND"
        )

    # The wiki's sort has its own route: a writer may set it, not only the owner.
    sorted =
      if o[:wiki_sort], do: HTTP.patch("/boards/#{enc(ref)}/tree", %{"sort" => o[:wiki_sort]})

    # #3361: the route and the flags come from set_board's definition;
    # --wiki-sort is spent on the request above.
    if(body == %{},
      do: sorted,
      else: SlipdockCLI.Op.run("set-board", [ref], Keyword.delete(o, :wiki_sort), [], body)
    )
    |> out(o, fn r ->
      IO.puts("updated board ##{r["board"]["id"]}: #{r["board"]["name"]}")
      tier_warning(r["board"])
      Enum.each(r["warnings"] || [], &IO.puts(:stderr, "warning: " <> &1))
    end)
  end

  def run("sprint", [ref], o) do
    body =
      compact(%{
        "name" => o[:name],
        "start" => o[:start],
        "days" => o[:days],
        "goal" => stdin_arg(o[:goal], "--goal")
      })

    HTTP.post("/boards/#{enc(ref)}/sprints", body)
    |> out(o, fn r ->
      c = r["card"]
      card_ok("started", r)
      IO.puts(Render.dim("#{c["start_date"]} → #{c["due_date"]}"))

      if sub = c["sub_board"],
        do:
          IO.puts(
            Render.dim(
              "add work with: slipdock sprint-add #{c["id"]} <card-id>...  (its board is ##{sub["id"]})"
            )
          )
    end)
  end

  def run("sprint", _, _),
    do: fail("usage: slipdock sprint <board> [--name N] [--start DATE] [--days N] [--goal TEXT]")

  def run("sprint-add", [id | cards], o) when cards != [] do
    HTTP.post("/cards/#{enc(id)}/sprint", %{"cards" => cards})
    |> out(o, fn r ->
      title = r["card"]["title"]
      n = length(r["added"])
      IO.puts("added #{n} card#{if n == 1, do: "", else: "s"} to #{title} (##{id})")
      Enum.each(r["added"], &IO.puts("  ##{&1["id"]} #{&1["title"]}"))

      Enum.each(r["skipped"], fn s ->
        IO.puts(Render.dim("  skipped ##{s["id"]}: #{s["reason"]}"))
      end)
    end)
  end

  def run("sprint-add", _, _),
    do: fail("usage: slipdock sprint-add <sprint-card-id> <card-id>...")

  def run("sprint-sources", [ref], o) do
    if o[:clear],
      do: put_sprint_sources(ref, [], o),
      else: HTTP.get("/boards/#{enc(ref)}/sprints/sources") |> out(o, &print_sprint_sources/1)
  end

  def run("sprint-sources", [ref | sources], o) do
    sources =
      Enum.map(sources, fn source ->
        case String.split(source, ":", parts: 2) do
          [board, lists] ->
            %{"board" => board, "lists" => lists |> String.split(",") |> Enum.map(&String.trim/1)}

          [board] ->
            %{"board" => board}
        end
      end)

    put_sprint_sources(ref, sources, o)
  end

  def run("sprint-sources", _, _),
    do:
      fail("usage: slipdock sprint-sources <board> [<source-board>[:list,list...]]... [--clear]")

  def run("sprint-plan", [id], o) do
    query = if o[:sort], do: "?sort=#{enc(o[:sort])}", else: ""

    HTTP.get("/cards/#{enc(id)}/sprint/plan#{query}")
    |> out(o, fn %{"plan" => p} ->
      s = p["sprint"]
      c = p["committed"]
      IO.puts("#{s["title"]} (##{s["id"]})  #{s["start"]} → #{s["due"]}")

      IO.puts(
        Render.dim("in it already: #{c["open"]} open of #{c["cards"]}, #{hours(c["estimate"])}")
      )

      if p["boards"] == [],
        do:
          IO.puts(
            "no sources yet — choose them with: slipdock sprint-sources <sprint-board> <board>"
          )

      Enum.each(p["boards"], fn g ->
        IO.puts("\n## #{g["board"]["name"]} (#{g["board"]["code"]})")

        Enum.each(g["lists"], fn l ->
          IO.puts("### #{l["name"]}  #{length(l["cards"])} cards")

          Enum.each(l["cards"], fn e ->
            scores = Enum.map_join(e["scores"], " ", fn {k, v} -> "#{k}:#{v}" end)
            est = if e["estimate_minutes"], do: hours(e["estimate_minutes"])
            est = if est && e["estimate_from_subcards"], do: "Σ" <> est, else: est
            sub = e["subcards"]

            extras =
              [
                e["priority"] != "none" && "prio:#{e["priority"]}",
                scores != "" && scores,
                e["votes"] > 0 && "votes:#{e["votes"]}",
                est && "est:#{est}",
                sub["total"] > 0 && e["sub_board_id"] && "⊞#{sub["done"]}/#{sub["total"]}",
                e["due_date"] && "due:#{e["due_date"]}"
              ]
              |> Enum.filter(& &1)
              |> Enum.join("  ")

            IO.puts("  ##{e["id"]} #{e["title"]}  " <> Render.dim(extras))
          end)
        end)
      end)
    end)
  end

  def run("sprint-plan", _, _),
    do:
      fail(
        "usage: slipdock sprint-plan <sprint-card-id> [--sort position|score|priority|estimate]"
      )

  def run("burndown", [id], o) do
    HTTP.get("/cards/#{enc(id)}/burndown")
    |> out(o, fn %{"burndown" => b} ->
      s = b["sprint"]
      IO.puts("#{s["title"]} (##{s["id"]})  #{s["start"]} → #{s["due"]}")
      IO.puts(Render.dim("#{b["done"]} of #{b["total"]} cards done"))
      width = max(b["total"], 1)

      Enum.each(b["days"], fn d ->
        ideal = :erlang.float_to_binary(d["ideal"] / 1, decimals: 1)

        case d["remaining"] do
          nil ->
            IO.puts(Render.dim("  #{d["date"]}     -  ideal #{ideal}"))

          n ->
            bar = String.duplicate("█", round(n * 30 / width))
            IO.puts("  #{d["date"]}  #{String.pad_leading("#{n}", 3)}  ideal #{ideal}  #{bar}")
        end
      end)
    end)
  end

  def run("burndown", _, _), do: fail("usage: slipdock burndown <sprint-card-id>")

  def run("velocity", [ref], o) do
    HTTP.get("/boards/#{enc(ref)}/sprints/velocity")
    |> out(o, fn %{"velocity" => v} ->
      if v["sprints"] == [], do: IO.puts("no sprints yet")

      Enum.each(v["sprints"], fn s ->
        state = if s["finished"], do: "", else: Render.dim("  (running)")

        IO.puts(
          "  ##{s["id"]} #{s["title"]}  #{s["start"]} → #{s["due"]}  " <>
            "#{s["completed"]} of #{s["committed"]} done#{state}"
        )
      end)

      if avg = v["average"], do: IO.puts("average velocity: #{avg} cards a sprint")
    end)
  end

  def run("velocity", _, _), do: fail("usage: slipdock velocity <board>")

  # Archiving a board puts it away without losing anything on it; restoring
  # brings it back where it was.
  def run("archive-board", [ref], o) do
    HTTP.post("/boards/#{enc(ref)}/archive", %{})
    |> out(o, fn r -> IO.puts("archived board #{r["board"]["name"]}") end)
  end

  def run("restore-board", [ref], o) do
    HTTP.post("/boards/#{enc(ref)}/restore", %{})
    |> out(o, fn r -> IO.puts("restored board #{r["board"]["name"]}") end)
  end

  # The order is the token holder's own: it moves nobody else's board index.
  # Boards left out fall to the end, oldest first.
  def run("order-boards", refs, o) when refs != [] do
    HTTP.post("/boards/order", %{"boards" => refs})
    |> out(o, &Render.boards(&1["boards"]))
  end

  def run("new-column", [ref | words], o) when words != [] do
    body =
      %{
        "name" => Enum.join(words, " "),
        "wip_limit" => o[:wip],
        "color" => o[:color],
        "category" => o[:category]
      }
      |> Map.merge(list_order(o))
      |> compact()

    HTTP.post("/boards/#{enc(ref)}/columns", body)
    |> out(o, fn r -> IO.puts("created column ##{r["column"]["id"]}: #{r["column"]["name"]}") end)
  end

  # `--category ""` clears the category (compact only drops options not given).
  def run("set-column", [ref | name], o) when name != [] do
    columns = fetch!("/boards/#{enc(ref)}/columns")["columns"]
    id = pick(columns, Enum.join(name, " "), "list", ref)

    body =
      %{
        "name" => o[:name],
        "wip_limit" => o[:wip],
        "color" => o[:color],
        "category" => o[:category],
        "show_age" => o[:show_age],
        "show_images" => o[:show_images]
      }
      |> Map.merge(list_order(o))
      |> compact()

    if body == %{},
      do:
        fail(
          "nothing to change: pass --name, --wip, --color, --category, --sort, --group, --show-age or --show-images"
        )

    HTTP.patch("/boards/#{enc(ref)}/columns/#{id}", body)
    |> out(o, fn r ->
      c = r["column"]

      IO.puts(
        "updated column ##{c["id"]}: #{c["name"]}#{if c["category"], do: " [#{c["category"]}]"}"
      )
    end)
  end

  def run("new-tag", [ref | words], o) when words != [] do
    SlipdockCLI.Op.run("new-tag", [ref | words], o)
    |> out(o, fn r ->
      said = if r["created"] == false, do: "already there: tag", else: "created tag"
      IO.puts("#{said} ##{r["tag"]["id"]}: #{r["tag"]["name"]}")
    end)
  end

  def run("save-view", [ref | words], o) when words != [] do
    body =
      view_query(o)
      |> Map.new(fn {k, v} -> {to_string(k), v} end)
      |> Map.put("name", Enum.join(words, " "))

    HTTP.post("/boards/#{enc(ref)}/views", body)
    |> out(o, fn r ->
      IO.puts(
        "saved view ##{r["view"]["id"]}: #{r["view"]["name"]}  " <> Render.dim(r["view"]["url"])
      )
    end)
  end

  def run("update-view", [ref, view], o) do
    body = view_query(o) |> Map.new(fn {k, v} -> {to_string(k), v} end) |> Map.delete("view")
    body = if o[:name], do: Map.put(body, "name", o[:name]), else: body
    if body == %{}, do: fail("nothing to change — pass view options or --name (see --help)")

    HTTP.patch("/boards/#{enc(ref)}/views/#{enc(view)}", body)
    |> out(o, fn r -> IO.puts("updated view ##{r["view"]["id"]}: #{r["view"]["name"]}") end)
  end

  def run("delete-view", [ref, view], o) do
    HTTP.delete("/boards/#{enc(ref)}/views/#{enc(view)}")
    |> out(o, fn _ -> IO.puts("deleted view #{view}") end)
  end

  def run(cmd, _args, _o), do: bad_usage(cmd)

  ## Helpers ------------------------------------------------------------------

  defp put_opt(map, _key, nil), do: map
  defp put_opt(map, key, value), do: Map.put(map, key, value)

  defp sha256(file) do
    file
    |> File.stream!(1_048_576)
    |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
    |> :crypto.hash_final()
    |> Base.encode16(case: :lower)
  end

  defp dependencies(id, others, key, o) do
    Enum.each(others, fn other ->
      result =
        if o[:off],
          do: HTTP.delete("/cards/#{enc(id)}/dependencies/#{enc(other)}"),
          else: HTTP.post("/cards/#{enc(id)}/dependencies", %{key => other})

      # Report errors as they happen; the final card print covers success.
      case result do
        {:ok, _} -> :ok
        error -> out(error, o, fn _ -> :ok end)
      end
    end)

    HTTP.get("/cards/#{enc(id)}") |> out(o, &card_ok("updated", &1))
  end

  # Said out loud, because it is not recoverable by trying again.
  defp note_losses(nil), do: :ok

  defp note_losses(moved) do
    [
      {moved["tags_created"], "tag", "created on the new board"},
      {moved["fields_dropped"], "field value", "dropped (no such field there)"},
      {moved["milestones_unpinned"], "milestone", "unpinned"}
    ]
    |> Enum.reject(fn {n, _, _} -> is_nil(n) or n == 0 end)
    |> Enum.each(fn {n, noun, what} ->
      IO.puts("  #{n} #{noun}#{if n == 1, do: "", else: "s"} #{what}")
    end)

    note_dropped_tags(moved)
  end

  # Tags the destination lacked and this user may not make there (#2990).
  defp note_dropped_tags(%{"tags_dropped" => [_ | _] = names} = reply),
    do: IO.puts("  tags left off: #{Enum.join(names, ", ")} (#{reply["tags_dropped_reason"]})")

  defp note_dropped_tags(_), do: :ok

  ## Favourites ---------------------------------------------------------------

  # `--ask` picks the question list and `--mode` names either explicitly.
  # `--search` is not a mode flag here: it is already the substring filter on
  # `cards`, and one switch meaning two things is worse than one extra switch.
  # `default` is what an unqualified command means (nil lists both).
  defp saved_mode(o, default) do
    cond do
      o[:mode] -> o[:mode]
      o[:ask] -> "ask"
      true -> default
    end
  end

  defp favourite(["card", id], o, dir), do: set_favourite("card", id, o, dir)

  defp favourite(["board", ref], o, dir) do
    set_favourite("board", fetch!("/boards/#{enc(ref)}")["board"]["id"], o, dir)
  end

  defp favourite(["list", ref | name], o, dir) when name != [] do
    columns = fetch!("/boards/#{enc(ref)}/columns")["columns"]
    set_favourite("column", pick(columns, Enum.join(name, " "), "list", ref), o, dir)
  end

  defp favourite(["view", ref | name], o, dir) when name != [] do
    views = fetch!("/boards/#{enc(ref)}/views")["views"]
    set_favourite("view", pick(views, Enum.join(name, " "), "view", ref), o, dir)
  end

  # A page answers to its code (W-31), its slug or board/slug, like every
  # other page command; the favourite is kept against its id.
  defp favourite(["page", ref], o, dir) do
    set_favourite("page", fetch!("/pages/#{enc(ref)}")["page"]["id"], o, dir)
  end

  defp favourite(_, _, _) do
    fail(
      "usage: slipdock fav card <id> | list <board> <column> | view <board> <view> | board <board> | page <page>"
    )
  end

  defp set_favourite(kind, id, o, :on) do
    HTTP.post("/favourites", %{"kind" => kind, "id" => id})
    |> out(o, fn r ->
      IO.puts("favourited: " <> describe(r["favourites"], kind, id))
    end)
  end

  defp set_favourite(kind, id, o, :off) do
    HTTP.delete("/favourites/#{enc(kind)}/#{enc(id)}")
    |> out(o, fn _ -> IO.puts("no longer a favourite: #{kind} #{id}") end)
  end

  # What the server says it just added, so the confirmation names the thing
  # rather than repeating the id back.
  defp describe(favourites, kind, id) do
    case Enum.find(
           favourites || [],
           &(&1["kind"] == kind and to_string(&1["resource_id"]) == to_string(id))
         ) do
      nil -> "#{kind} #{id}"
      f -> "#{kind} “#{f["name"]}” — #{f["url"]}"
    end
  end

  # A list or a view named on the command line, resolved to its id the way
  # the rest of the CLI resolves things: by id, else by name, case-insensitively.
  defp pick(items, ref, what, board) do
    match =
      Enum.find(items, &(to_string(&1["id"]) == ref)) ||
        Enum.find(items, &(String.downcase(&1["name"]) == String.downcase(ref)))

    case match do
      nil ->
        names = Enum.map_join(items, ", ", &~s("#{&1["name"]}"))
        fail(~s(no #{what} called "#{ref}" on #{board}. There is: #{names}))

      item ->
        item["id"]
    end
  end

  # Swimlane configuration from CLI options, as API query/body params.
  # Absent options are left out so the server falls back to the saved view
  # (or the defaults).
  defp view_query(o) do
    done =
      cond do
        o[:done] -> "only"
        o[:open] -> "hide"
        true -> nil
      end

    [
      view: o[:view],
      rows: o[:rows],
      cols: o[:cols],
      unit: o[:unit],
      sort: o[:sort],
      dir: if(o[:descending], do: "desc"),
      empty: if(o[:show_empty], do: "show"),
      q: o[:search],
      due: o[:due],
      done: done,
      kinds: kind_values(o) |> Enum.join(",") |> presence(),
      tags: joined(o, :tag),
      priorities: joined(o, :priority),
      flags: joined(o, :flag),
      columns: joined(o, :column)
    ]
    |> Enum.reject(fn {_, v} -> is_nil(v) end)
  end

  # `--kind card` and `--kind cards` both read well on the command line, so
  # both are taken; the API's vocabulary is the singular one.
  defp kind_values(o), do: o |> Keyword.get_values(:kind) |> Enum.map(&singular_kind/1)

  defp singular_kind("cards"), do: "card"
  defp singular_kind("documents"), do: "document"
  defp singular_kind("docs"), do: "document"
  defp singular_kind("doc"), do: "document"
  defp singular_kind("pages"), do: "page"
  defp singular_kind("wiki"), do: "page"
  defp singular_kind(other), do: other

  defp presence(""), do: nil
  defp presence(string), do: string

  defp joined(o, key) do
    case Keyword.get_values(o, key) do
      [] -> nil
      values -> Enum.join(values, ",")
    end
  end

  defp each(ids, o, fun, verb) do
    Enum.each(ids, fn id -> fun.(id) |> out(o, &card_ok(verb, &1)) end)
  end

  # A card is a number; anything else — "W-31", "board-code/slug" — names a
  # wiki page. A page holds comments, a checklist, status updates, web links
  # and votes in the same tables a card does (see `Slipdock.Boards.Owned`), so
  # the commands below take either and only the path changes.
  # The server does the work in the background; ask after it until it is not
  # running any more. The interval is the environment's so tests need not wait.
  defp await_transcript(%{"transcript_status" => "running"} = a, card) do
    Process.sleep(poll_ms())

    case HTTP.get("/cards/#{enc(card)}/attachments") do
      {:ok, %{"attachments" => list}} ->
        list |> Enum.find(a, &(&1["id"] == a["id"])) |> await_transcript(card)

      other ->
        out(other, [], fn _ -> fail("unexpected answer while waiting for the transcript") end)
    end
  end

  defp await_transcript(a, _card), do: a

  defp poll_ms do
    case Integer.parse(System.get_env("SLIPDOCK_POLL_MS") || "") do
      {ms, ""} when ms >= 0 -> ms
      _ -> 3_000
    end
  end

  defp print_document_text(%{"status" => "failed", "error" => error}),
    do: fail("couldn't read the text: #{error}")

  defp print_document_text(%{"status" => "done", "text" => text}) when text in [nil, ""],
    do: IO.puts("no text was found in the file")

  defp print_document_text(%{"status" => "done", "text" => text}), do: IO.puts(text)
  defp print_document_text(%{"status" => nil}), do: fail("only PDFs and images are read for text")
  defp print_document_text(_), do: IO.puts("not read yet")

  defp print_transcript(%{"transcript_status" => "done"} = a) do
    case a["transcript"] do
      t when t in [nil, ""] -> IO.puts("#{a["filename"]}: no speech was found")
      t -> IO.puts(t)
    end
  end

  defp print_transcript(%{"transcript_status" => "failed"} = a),
    do: fail("couldn't transcribe #{a["filename"]}: #{a["transcript_error"]}")

  defp print_transcript(a), do: fail("#{a["filename"]} was not transcribed")

  defp item_path(ref, suffix) do
    ref = to_string(ref)

    case Integer.parse(ref) do
      {_, ""} -> "/cards/#{enc(ref)}#{suffix}"
      _ -> "/pages/#{enc(ref)}#{suffix}"
    end
  end

  defp save_download(aid, dest, o) do
    part = dest <> ".part"
    fetch_file(aid, part, o)
    File.rename!(part, dest)
    size = File.stat!(dest).size

    if o[:json],
      do: Render.json(%{"attachment" => aid, "path" => dest, "size" => size}),
      else: IO.puts("saved attachment ##{aid} to #{dest} (#{size} bytes)")
  end

  defp fetch_file(aid, dest, o) do
    case HTTP.download("/attachments/#{enc(aid)}/file", dest) do
      :ok ->
        :ok

      error ->
        File.rm(dest)
        out(error, o, & &1)
    end
  end

  # Where a download with no --out goes: only the file's name, whatever the
  # server sent, so it never writes outside the directory it was run in, and
  # never over a file that is already there unless --force says so.
  @doc false
  def download_dest(filename, aid, o) do
    dest =
      case Path.basename(to_string(filename)) do
        name when name in ["", ".", ".."] -> "attachment-#{aid}"
        name -> name
      end

    if File.exists?(dest) and !o[:force],
      do: {:error, "#{dest} is already here: --force overwrites it, --out saves it elsewhere"},
      else: {:ok, dest}
  end

  defp item_name(ref) do
    case Integer.parse(to_string(ref)) do
      {_, ""} -> "card ##{ref}"
      _ -> "page #{ref}"
    end
  end

  # One --assignee is "assignee", as it always was; several are the whole set.
  defp assignees(o) do
    case Keyword.get_values(o, :assignee) do
      [] -> %{}
      [one] -> %{"assignee" => one}
      many -> %{"assignees" => many}
    end
  end

  defp put_sprint_sources(ref, sources, o) do
    HTTP.put("/boards/#{enc(ref)}/sprints/sources", %{"sources" => sources})
    |> out(o, &print_sprint_sources/1)
  end

  defp print_sprint_sources(%{"sources" => []}),
    do: IO.puts("no sources: Add cards… browses board by board")

  defp print_sprint_sources(%{"sources" => sources}) do
    Enum.each(sources, fn s ->
      lists =
        if s["all_open_lists"],
          do: "every open list",
          else: Enum.map_join(s["lists"], ", ", & &1["name"])

      IO.puts("  #{s["board"]["name"]} (#{s["board"]["code"]}): #{lists}")
    end)
  end

  defp hours(nil), do: "0h"

  defp hours(minutes) do
    h = Float.round(minutes / 60, 1)
    if h == trunc(h), do: "#{trunc(h)}h", else: "#{h}h"
  end

  # How a list draws its cards. `--sort` sets the direction too, ascending
  # unless `--descending`; `--sort position` and `--group none` put back board
  # order and one run of cards.
  defp list_order(o) do
    %{
      "sort_by" => o[:sort],
      "sort_dir" => if(o[:sort], do: if(o[:descending], do: "desc", else: "asc")),
      "group_by" => o[:group]
    }
  end

  # A --list as `Name[:wip[:color]]`.
  defp list_spec(spec) do
    case String.split(spec, ":") do
      [name] -> %{"name" => name}
      [name, wip] -> %{"name" => name, "wip_limit" => wip}
      [name, wip, color | _] -> %{"name" => name, "wip_limit" => wip, "color" => color}
    end
  end

  @doc false
  # The card ids first, then the moment, which may be several words.
  def snooze_args(args) do
    case Enum.split_while(args, &card_id?/1) do
      {[], _} ->
        {:error, "usage: slipdock snooze <id>... <when> [--note T] [--notify]"}

      {_ids, []} ->
        {:error, "snooze until when? A date (2026-11-02), tomorrow, mon, next week, in 3 days"}

      {ids, words} ->
        {:ok, Enum.map(ids, &String.trim_leading(&1, "#")), Enum.join(words, " ")}
    end
  end

  defp card_id?(arg), do: String.match?(arg, ~r/^#?\d+$/)

  defp each_card(ids, fun), do: Enum.each(ids, &fun.(String.trim_leading(&1, "#")))

  # --ends is a date or "never"; --count N ends it after N in all.
  defp repeat_ends(o) do
    cond do
      o[:count] -> %{"ends" => "after", "count" => o[:count]}
      Enum.member?(["never", "none"], o[:ends]) -> %{"ends" => "never"}
      o[:ends] -> %{"ends" => "on", "ends_on" => o[:ends]}
      true -> %{}
    end
  end

  # The note given outright, read from a file, or piped in (`--body -`).
  # The runner job this agent runs under, if it does: what its wait parks.
  defp job_from_env do
    case String.trim(System.get_env("SLIPDOCK_JOB_ID") || "") do
      "" -> nil
      job -> job
    end
  end

  # A status note: the words win, as a comment's do; with neither, no note.
  defp status_note([], o), do: if(o[:body] || o[:file], do: handoff_body(o), else: "")
  defp status_note(words, _o), do: Enum.join(words, " ")

  defp handoff_body(o) do
    cond do
      o[:file] == "-" or o[:body] == "-" -> read_stdin()
      o[:file] -> File.read!(o[:file])
      true -> o[:body]
    end
  end

  defp read_stdin do
    case IO.read(:stdio, :eof) do
      text when is_binary(text) -> text
      :eof -> ""
      _ -> fail("could not read the note from stdin")
    end
  end

  @edges [top: :border_top, right: :border_right, bottom: :border_bottom, left: :border_left]

  @doc """
  The edge colours (#1209) asked for: `--border C` (or `--no-border`) for
  all four, then `--border-top C` and the rest for one, which wins. `none`
  takes a colour off, which the server reads as "".
  """
  def borders(o) do
    all =
      cond do
        o[:no_border] -> ""
        o[:border] -> edge_colour(o[:border])
        true -> nil
      end

    Map.new(@edges, fn {_edge, key} ->
      one = o[key]
      {Atom.to_string(key), if(one, do: edge_colour(one), else: all)}
    end)
  end

  defp edge_colour(c) when c in ["none", ""], do: ""
  defp edge_colour(c), do: c

  # --handoff-prompt-file wins over --handoff-prompt (#1212).
  defp handoff_prompt(o) do
    case o[:handoff_prompt_file] do
      nil ->
        o[:handoff_prompt]

      path ->
        case File.read(path) do
          {:ok, text} -> text
          {:error, why} -> fail("can't read #{path}: #{:file.format_error(why)}")
        end
    end
  end

  defp handoff_deleted(id, r) do
    IO.puts("deleted the handoff on ##{id}: #{r["deleted"]["next_step"]}")

    case r["handoff"] do
      %{"next_step" => next} -> IO.puts("current again: #{next}")
      _ -> IO.puts("the card has no handoff now")
    end
  end

  # Why a wait is withdrawn, `--reason -` from stdin (#2678).
  defp withdraw_query(o) do
    case stdin_arg(o[:reason], "--reason") do
      nil -> []
      reason -> [reason: reason]
    end
  end

  # Opens a wait (#1114): words as `needs`, `--question` once per question
  # (#1220). A lone `-` reads it from stdin (#3001), so a question that sets
  # out its options as a Markdown list keeps its line breaks.
  defp open_wait(id, words, o) do
    body =
      compact(%{
        "needs" => words |> Enum.join(" ") |> stdin_arg("the question") |> nonempty(),
        "questions" => nonempty(Keyword.get_values(o, :question)),
        "on" => o[:wait_on],
        "choices" => nonempty(Keyword.get_values(o, :choice)),
        "job_id" => o[:job] || job_from_env(),
        # The kind of question (#1949), which picks who it goes to.
        "question" => o |> Keyword.get_values(:kind) |> List.last(),
        # The choice it proposes (#2096): the one-click answer.
        "default" => o[:default]
      })

    HTTP.post("/cards/#{enc(id)}/wait", body)
    |> out(o, fn r -> IO.puts("##{id} " <> Render.wait_line(r["wait"])) end)
  end

  @doc false
  # `--profile-tier schema=none --profile-tier spike=default` → the tiers
  # to change (#1952); nil when none was given.
  def profile_tiers(o) do
    case Keyword.get_values(o, :profile_tier) do
      [] ->
        nil

      given ->
        Map.new(given, &profile_tier/1)
    end
  end

  defp profile_tier(pair) do
    case String.split(pair, "=", parts: 2) do
      [profile, tier] when profile != "" -> {String.trim(profile), String.trim(tier)}
      _ -> fail("--profile-tier takes PROFILE=TIER, e.g. --profile-tier schema=before_merge")
    end
  end

  # Said loudly (#1952): security set to none merges a security change on
  # an agent's word alone.
  @doc false
  def tier_warning(%{"profile_tiers" => %{"security" => "none"}}),
    do:
      IO.puts(
        :stderr,
        "warning: security is set to none: an agent's acceptance merges a security change " <>
          "with no person looking at it first"
      )

  def tier_warning(_board), do: :ok

  @doc false
  # `--route product=a@example.com,b@example.com --no-route ux` → the
  # routes to change; nil when neither was given.
  def wait_routes(o) do
    set =
      for route <- Keyword.get_values(o, :route) do
        case String.split(route, "=", parts: 2) do
          [kind, emails] when kind != "" -> {String.trim(kind), split_list(emails)}
          _ -> fail("--route takes KIND=EMAIL[,EMAIL], e.g. --route product=pat@example.com")
        end
      end

    off = for kind <- Keyword.get_values(o, :no_route), do: {String.trim(kind), []}

    case set ++ off do
      [] -> nil
      routes -> Map.new(routes)
    end
  end

  # A board, or your wiki, pinned to the header (#1205).
  defp add_header(target, o) do
    unless o[:icon], do: fail("--icon is required (slipdock header lists the icons)")

    HTTP.post("/header-links", Map.put(target, "icon", o[:icon]))
    |> out(o, fn r ->
      link = r["header_link"]
      name = if link["board"], do: link["board"]["name"], else: "your wiki"
      IO.puts("pinned #{name} to the header as #{link["icon"]}")
    end)
  end

  # The change a completion carries (#2017): `--diff-base REF` counts it
  # from git, between REF and the evidence's commit (else HEAD);
  # `--changed-lines` and `--changed-files` give it by hand, and win.
  defp change(o) do
    counted =
      case o[:diff_base] do
        nil -> %{}
        base -> git_change(base, o[:evidence_commit] || "HEAD")
      end

    Map.merge(
      counted,
      compact(%{
        "changed_lines" => o[:changed_lines],
        "changed_files" => o[:changed_files] && split_list(o[:changed_files])
      })
    )
  end

  defp git_change(base, commit) do
    case System.cmd("git", ["diff", "--numstat", "--no-renames", "#{base}...#{commit}"],
           stderr_to_stdout: true
         ) do
      {out, 0} -> numstat(out)
      {out, _} -> fail("--diff-base #{base}: git diff failed: #{String.trim(out)}")
    end
  end

  @doc """
  `git diff --numstat` output as the change a completion carries:
  `changed_lines` (added plus removed; a binary file counts none) and
  `changed_files`.
  """
  def numstat(out) do
    rows =
      for line <- String.split(out, "\n", trim: true),
          [added, removed, path] <- [String.split(line, "\t", parts: 3)],
          do: {count(added) + count(removed), path}

    %{
      "changed_lines" => rows |> Enum.map(&elem(&1, 0)) |> Enum.sum(),
      "changed_files" => Enum.map(rows, &elem(&1, 1))
    }
  end

  defp count(text) do
    case Integer.parse(text) do
      {n, ""} -> n
      _ -> 0
    end
  end

  defp split_list(text),
    do: text |> String.split(",") |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

  # --suite passed:38:0 → the suite's result and its counts (#1623).
  defp suite(text) do
    case String.split(text, ":") do
      [result | counts] when result in ["passed", "failed"] and length(counts) <= 2 ->
        counts
        |> Enum.map(&Integer.parse/1)
        |> Enum.zip(["passed", "failed"])
        |> Enum.reduce(%{"result" => result}, fn
          {{n, ""}, key}, acc when n >= 0 -> Map.put(acc, key, n)
          _, _ -> fail("--suite: counts are whole numbers, as in passed:38:0")
        end)

      _ ->
        fail("--suite is passed or failed, then the counts: passed:38:0")
    end
  end

  defp verified_word("accept"), do: "accepted"
  defp verified_word("reject"), do: "rejected"
  defp verified_word("merged"), do: "marked merged"
  defp verified_word("agree"), do: "audited: agrees"
  defp verified_word("disagree"), do: "audited: disagrees"

  # The rules for a set of paths (#1774), behind `handbook --paths`.
  @rule_paths 40

  defp handbook_rules(ref, o) do
    if card_ref?(ref), do: fail("--paths takes a board: slipdock handbook <board> --paths …")

    case rule_paths(o) do
      [] ->
        fail("no paths: --paths a,b or --paths-from - (one per line)")

      paths ->
        paths
        |> Enum.chunk_every(@rule_paths)
        |> Enum.reduce_while({:ok, nil}, &ask_rules(ref, &1, &2))
        |> out(o, &Render.handbook_for_paths/1)
    end
  end

  defp ask_rules(ref, chunk, {:ok, acc}) do
    case HTTP.get("/boards/#{enc(ref)}/handbook", paths: Enum.join(chunk, ",")) do
      {:ok, data} -> {:cont, {:ok, merge_rules(acc, data)}}
      error -> {:halt, error}
    end
  end

  defp rule_paths(o) do
    from_file =
      case o[:paths_from] do
        nil -> ""
        "-" -> read_stdin()
        file -> File.read!(file)
      end

    [o[:paths] || "", from_file]
    |> Enum.flat_map(&String.split(&1, [",", "\n"]))
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  # One answer from several: the rules once each, `must` first, and the
  # pages once each.
  defp merge_rules(nil, data), do: data
  defp merge_rules(acc, %{"handbook" => nil}), do: acc
  defp merge_rules(%{"handbook" => nil}, data), do: data

  defp merge_rules(%{"handbook" => a} = acc, %{"handbook" => b}) do
    rules =
      (a["rules"] ++ b["rules"])
      |> Enum.uniq_by(& &1["id"])
      |> Enum.sort_by(&if(&1["severity"] == "must", do: 0, else: 1))

    handbook =
      %{a | "rules" => rules, "paths" => a["paths"] ++ b["paths"]}
      |> merge_pages(a["pages"], b["pages"])

    %{acc | "handbook" => handbook}
  end

  # Pages once each, their path counts added up, most first.
  defp merge_pages(h, nil, nil), do: h

  defp merge_pages(h, a, b) do
    pages =
      ((a || []) ++ (b || []))
      |> Enum.group_by(& &1["code"])
      |> Enum.map(fn {_code, [first | _] = same} ->
        Map.put(first, "paths", Enum.sum(Enum.map(same, &(&1["paths"] || 0))))
      end)
      |> Enum.sort_by(&(-&1["paths"]))

    Map.put(h, "pages", pages)
  end

  # The verdict in parts (#1778): each `--check`, then `--checks-file`'s
  # lines, or its JSON map of parts as it is. nil when none are given.
  # `--profile P`, or `--no-profile` as the "" that clears it (#1951).
  defp profile_arg(o), do: if(o[:no_profile], do: "", else: o[:profile])

  @doc "`--profiles on|off` (#1951) as the boolean the server takes, or `:error`."
  def on_off(value) do
    case String.downcase(String.trim(value)) do
      v when v in ["on", "true", "yes"] -> true
      v when v in ["off", "false", "no"] -> false
      _ -> :error
    end
  end

  # `--agentic-building on|off` (#2011), nil when not given.
  # --release-age-cap N|off (#2834): hours, or off ("" clears it on the server).
  defp release_age_cap(cap) do
    case parse_release_age_cap(cap) do
      {:error, message} -> fail(message)
      value -> value
    end
  end

  @doc false
  # What --release-command sends: nil (not given), "" (the default again)
  # or the command.
  def release_command(nil), do: nil
  def release_command("default"), do: ""
  def release_command(command), do: command

  defp release_mode(nil), do: nil
  defp release_mode(mode), do: String.replace(mode, "-", "_")

  @doc false
  # What --release-age-cap sends: nil (not given), "" (off) or the hours;
  # anything else is `{:error, message}` (the usage error halts, so the
  # parse is its own function to test).
  def parse_release_age_cap(nil), do: nil
  def parse_release_age_cap(cap) when cap in ["off", "none", ""], do: ""

  def parse_release_age_cap(cap) do
    case Integer.parse(cap) do
      {hours, ""} -> hours
      _ -> {:error, "--release-age-cap takes a number of hours or off, not #{inspect(cap)}"}
    end
  end

  defp agentic_building(%{agentic_building: value}) when is_binary(value),
    do: on_off!(value, "--agentic-building")

  defp agentic_building(o) when is_list(o), do: agentic_building(Map.new(o))
  defp agentic_building(_o), do: nil

  defp error_signals(o) when is_list(o), do: error_signals(Map.new(o))

  defp error_signals(%{error_signals: value}) when is_binary(value),
    do: on_off!(value, "--error-signals")

  defp error_signals(_o), do: nil

  defp on_off!(value, flag) do
    case on_off(value) do
      :error -> fail("#{flag} takes on or off, not #{inspect(value)}")
      bool -> bool
    end
  end

  # `--no-caused-by` and `--no-missed-by` (#1946): a null clears each.
  defp incident_clears(body, o) do
    Enum.reduce([no_caused_by: "caused_by", no_missed_by: "missed_by"], body, fn {flag, key}, b ->
      if o[flag], do: Map.put(b, key, nil), else: b
    end)
  end

  defp verify_checks(o) do
    given = Keyword.get_values(o, :check)

    from_file =
      case o[:checks_file] do
        nil -> []
        "-" -> checks_text(IO.read(:stdio, :eof))
        file -> checks_text(File.read!(file))
      end

    case {given, from_file} do
      {[], []} -> nil
      {[], %{} = map} -> map
      {_, %{}} -> fail("--checks-file with a JSON map can't be mixed with --check")
      {given, lines} -> given ++ lines
    end
  end

  defp checks_text(text) do
    text = String.trim(text || "")

    if String.starts_with?(text, "{") do
      case :json.decode(text) do
        %{} = map -> map
        _ -> fail("--checks-file: a JSON file holds a map of parts")
      end
    else
      text
      |> String.split("\n")
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&Enum.member?(["", "#"], &1))
    end
  rescue
    ErlangError -> fail("--checks-file: not valid JSON")
  end
end

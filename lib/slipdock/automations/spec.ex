defmodule Slipdock.Automations.Spec do
  @moduledoc """
  The shape of an automation rule, and the one place that knows it.

  A spec is a map with three keys:

      %{
        "trigger"    => %{"type" => "card_created", "column" => "Doing"},
        "conditions" => [%{"field" => "priority", "op" => "is", "value" => "high"}],
        "actions"    => [%{"type" => "email", "to" => "ops@example.com", ...}]
      }

  `validate/1` checks and normalises one (dropping unknown keys, coercing
  numbers, defaulting what can be defaulted); `summary/1` turns it back into
  a sentence for the UI; `catalogue/0` renders the whole vocabulary as text
  for the model that writes specs from plain language. Keeping all three
  next to the definitions means the prompt can never drift from the runner.
  """

  # {type, required keys, optional keys, blurb}
  @event_triggers [
    {"card_created", [], ["column"], "a card is added (optionally to one list)"},
    {"card_entered", [], ["column"],
     "a card arrives in a list, either added there or moved there from another"},
    {"card_moved", [], ["from", "to"], "a card moves between lists"},
    {"card_updated", [], ["field"],
     "a card changes (field: title, description, priority, due_date, start_date, percent_complete, " <>
       "assignee, flags, color, bar, paths, profile, verify_state — verify_state changes when " <>
       "an agent submits it for verification and when it is accepted or rejected)"},
    {"card_completed", [], [], "a card is ticked off"},
    {"card_reopened", [], [], "a completed card is reopened"},
    {"card_archived", [], [], "a card is archived"},
    {"card_woken", [], [],
     "a snoozed card wakes up — its time came, someone woke it, or someone else's comment or assignment did"},
    {"card_unblocked", [], [],
     "the last unfinished card a card depends on is completed or archived (a card flagged blocked loses the flag first)"},
    {"card_assigned", [], ["assignee"], "a card is assigned to someone"},
    {"comment_added", [], [], "someone comments on a card"},
    {"tag_added", [], ["tag"], "a tag is put on a card"},
    {"flag_added", [], ["flag"],
     "a flag is put on a card (flagged, blocked, review, waiting, starred, stuck)"},
    {"card_activity", [], [],
     "anything happens to a card — added, moved, changed, commented on, tagged or archived; once per change"},
    {"card_emailed", [], ["column"],
     "a card arrives by email (#1275) — mail to a board's card address or a personal add- " <>
       "address — once its description and files are on it (column: only cards it puts in that " <>
       "list). Placeholders {{email.from}}, {{email.subject}}"},
    {"page_emailed", [], ["folder", "how"],
     "a wiki page arrives by email (#1275): mail to a page or folder address makes one (how: " <>
       "new) or adds to one with a “+ Title” subject (how: added); default either. folder: only " <>
       "pages in that folder, by path (Inbox, Notes/Calls). The rule acts on the page: " <>
       "add_flags, remove_flags, set_priority, add_tags, remove_tags, set_due_date, " <>
       "clear_due_date, assign, unassign, and the actions that need no card (email, alert, log, webhook, create_card, garden). " <>
       "Placeholders {{page.title}}, {{page.code}}, {{page.url}}, {{page.folder}}, " <>
       "{{email.from}}, {{email.subject}}"},
    {"job_finished", [], ["outcome", "pool"],
     "a runner job sent for a card ends, once per job (outcome: any of done, failed, " <>
       "cancelled, timeout, parked — how it ended, parked meaning on a question for a " <>
       "person — and requeued or gave_up — a list_top rule with requeue_stuck put its " <>
       "card back, or gave up on it; default any; pool: only " <>
       "that pool's jobs). Placeholders {{job.id}}, {{job.status}}, {{job.outcome}}, " <>
       "{{job.pool}}, {{job.runner}}, {{job.exit_code}}, {{job.error}}"},
    {"health_flagged", [], ["detector"],
     "the health monitor flagged something stuck it could not fix (W-2310): a card it " <>
       "flagged stuck, or a board alert when no card is involved (detector: only that " <>
       "detector's, e.g. no_runner, deadlock). Placeholders {{incident.id}}, " <>
       "{{incident.detector}}, {{incident.summary}}, {{incident.url}}"}
  ]

  @job_outcomes ~w(done failed cancelled timeout parked requeued gave_up)

  # How mail reaches a page: it makes one, or adds to one (`+ Title`).
  @page_email_hows ~w(new added)

  # What a rule can do when what arrived is a page, not a card (#1275): the
  # facets a page shares with a card, and the actions that need no card.
  @page_actions ~w(email alert set_priority add_tags remove_tags add_flags remove_flags assign
                   unassign set_due_date clear_due_date create_card webhook log garden)

  @scheduled_triggers [
    {"card_stale", ["days"], ["column"], "a card has not been touched for N days"},
    {"card_due_soon", [], ["within_hours", "within_days"],
     "a card's due date is closer than the given window (default 24 hours)"},
    {"card_overdue", [], ["by_days"], "a card's due date has passed"},
    {"card_starts_soon", [], ["within_days"], "a card's start date is coming up"},
    {"schedule", [], ["at", "weekday"],
     "the clock, once a day at \"HH:MM\" (optionally only on one weekday, 1 = Monday)"}
  ]

  # Neither an event nor the clock: the rule keeps one job open for a runner
  # pool, refilled from the top of a list whenever the last one ends (see
  # `Slipdock.Automations.feed/1`). It has to queue a job, or there is
  # nothing to say when it is busy.
  @feed_triggers [
    {"list_top", ["column"], ["unassigned", "backfill"],
     "keeps a runner busy with a list, in its order: whenever nothing this rule queued is " <>
       "still open, the top open card of the list is sent (skipping completed, archived, " <>
       "dependency-blocked and blocked or waiting flagged cards; unassigned: true skips " <>
       "assigned ones too; backfill: true sends only while the pool's feeds on the ready " <>
       "and Scheduled lists have nothing they could start, as a Housekeeping list's do). " <>
       "Needs a runner action"}
  ]

  @condition_fields ~w(card column priority tag assignee flag title description completed
                       archived blocked has_due_date has_assignee due_date start_date
                       percent_complete health age_days has_doc bar paths profile
                       verify_state origin)

  @condition_ops ~w(is is_not contains not_contains any_of none_of is_set is_not_set
                    before after within_days older_than_days gt lt)

  # {type, required keys, optional keys, blurb}
  @actions [
    {"email", ["to"], ["subject", "body"], "send an email"},
    {"notify_assignee", [], ["subject", "body"], "email everybody the card is assigned to"},
    {"alert", [], ["title", "body", "severity"],
     "raise a dismissable alert in the header bar (severity: info, warning, urgent); " <>
       "with no title it is called `<rule>: <card> <date>`"},
    {"move_card", ["column"], [], "move the card to another list"},
    {"set_bar", ["bar"], [],
     "set what done means for the card (its bar; none clears it). A rule may change a bar " <>
       "that locked when work started, as a person may: only agents are held to it"},
    {"set_paths", ["paths"], ["mode"],
     "set the paths the card's work will touch, which scope its handbook rules: globs relative to the repository " <>
       "(lib/foo/**, docs/manual.md; none clears them). mode: replace (the default), add or remove"},
    {"set_profile", ["profile"], [],
     "set what kind of change the card is (security, schema, feature, fix, docs, spike, " <>
       "or none). Recorded as set by a rule; unlike an agent, a rule may lower it"},
    {"set_priority", ["priority"], [], "set the priority (none, low, medium, high, critical)"},
    {"set_colours", [],
     ["cover", "border", "border_top", "border_right", "border_bottom", "border_left"],
     "colour the card (#1210): cover and each edge take a palette colour (slate, red, orange, " <>
       "amber, lime, emerald, teal, sky, indigo, violet, fuchsia, rose) or none to take it off; " <>
       "border sets all four edges, border_top/right/bottom/left one each (and win over border)"},
    {"add_tags", ["tags"], [], "put existing tags on the card"},
    {"remove_tags", ["tags"], [], "take tags off the card"},
    {"add_flags", ["flags"], [],
     "raise flags (flagged, blocked, review, waiting, starred, stuck)"},
    {"remove_flags", ["flags"], [], "lower flags"},
    {"assign", ["assignee"], [],
     "assign the card to a person (name or email), in place of whoever had it"},
    {"unassign", [], [], "leave the card unassigned"},
    {"comment", ["body"], [], "add a comment to the card"},
    {"set_due_date", [], ["date", "in_days"],
     "set the due date, either a YYYY-MM-DD date or in_days from today"},
    {"clear_due_date", [], [], "remove the due date"},
    {"complete_card", [], [], "tick the card off"},
    {"reopen_card", [], [], "un-tick the card"},
    {"archive_card", [], [], "archive the card"},
    {"add_checklist_items", ["items"], [], "add checklist items to the card"},
    {"create_card", [],
     ["title", "column", "description", "priority", "due_date", "assignee", "tags"],
     "add a new card to a list; with no title it is called `<rule>: <card> <date>`"},
    {"create_page", [], ["title", "template", "parent", "body", "summary"],
     "start a wiki page for the card, pinned to it (from a template page if named)"},
    {"webhook", ["url"], ["method"],
     "call a URL back with the card — its title, a link to it, its dates, flags and status. " <>
       "method: post (the default), put or patch send JSON; get puts the same fields in the " <>
       "query string. The URL may itself use placeholders"},
    {"log", ["message"], [], "write a line into the board's activity log"},
    {"garden", [], ["severity"],
     "look the board (and every board beneath it) over with the gardener and raise one " <>
       "header alert saying how many tidy-up suggestions are open, linking to Tidy up; " <>
       "applies nothing (severity: info, warning, urgent; default info)"},
    {"runner", ["pool"], ["kind", "prompt", "wait_while_doing", "requeue_stuck"],
     "send the card to a coding agent on one of the user's own machines: queue a job for the " <>
       "runners of that pool, which run the kind of job named (claude by default) with the " <>
       "prompt (the card's title, link and description by default). The runner's own config " <>
       "decides what each kind runs. At most one open job per card from any rule: a card " <>
       "some rule already has an open job for gets no second one. " <>
       "wait_while_doing: true keeps the job queued while any other open card is in an " <>
       "in-progress list on the card's board. requeue_stuck: N (list_top rules only, 0-10) " <>
       "puts a card its job left in an in-progress list back on top of the rule's list, " <>
       "with a comment, up to N times, then flags it blocked and leaves it"}
  ]

  @colour_keys ~w(cover border border_top border_right border_bottom border_left)

  # Names people (and models) reach for that mean an action we already have.
  @action_aliases %{
    "set_colors" => "set_colours",
    "set_color" => "set_colours",
    "set_colour" => "set_colours",
    "callback" => "webhook",
    "http" => "webhook",
    "post" => "webhook",
    "send_to_runner" => "runner",
    "send to runner" => "runner"
  }

  # What text in an action (a subject, a comment, an alert body) may refer to.
  @placeholders ~w({{card.title}} {{card.id}} {{card.url}} {{card.description}} {{card.priority}}
                   {{card.column}} {{card.assignee}} {{card.due_date}} {{card.start_date}}
                   {{card.tags}} {{card.flags}} {{card.status}} {{card.bar}} {{card.paths}}
                   {{card.profile}} {{card.verify_state}} {{board.name}} {{board.url}}
                   {{today}} {{now}} {{event}} {{rule.name}})

  @triggers @event_triggers ++ @scheduled_triggers ++ @feed_triggers

  # A rule is a handful of things to do, not a mailing list: these bound how
  # much one save can make the server send.
  @max_actions 20
  @max_recipients 10

  @scheduled_types Enum.map(@scheduled_triggers, &elem(&1, 0))
  @feed_types Enum.map(@feed_triggers, &elem(&1, 0))
  @trigger_types Enum.map(@triggers, &elem(&1, 0))
  @action_types Enum.map(@actions, &elem(&1, 0))

  def trigger_types, do: @trigger_types
  def action_types, do: @action_types
  def scheduled_types, do: @scheduled_types
  def feed_types, do: @feed_types
  def max_actions, do: @max_actions
  def max_recipients, do: @max_recipients
  def condition_fields, do: @condition_fields
  def condition_ops, do: @condition_ops

  @doc "Whether the spec's trigger is driven by the clock rather than an event."
  def scheduled?(spec), do: Enum.member?(@scheduled_types, trigger_type(spec))

  @doc "Whether the spec keeps a runner fed from the top of a list (`list_top`)."
  def feed?(spec), do: Enum.member?(@feed_types, trigger_type(spec))

  @doc "The spec's trigger type, or nil."
  def trigger_type(%{"trigger" => %{"type" => type}}) when is_binary(type), do: type
  def trigger_type(_), do: nil

  @doc "The spec's actions, or an empty list."
  def actions(%{"actions" => actions}) when is_list(actions), do: actions
  def actions(_), do: []

  @doc "The spec's conditions, or an empty list."
  def conditions(%{"conditions" => conditions}) when is_list(conditions), do: conditions
  def conditions(_), do: []

  ## Validation ---------------------------------------------------------------

  @doc """
  Checks a spec and returns `{:ok, normalised}` or `{:error, message}`.
  Unknown keys are dropped, so a chatty model can't smuggle anything past
  the runner; numbers arriving as strings are coerced.
  """
  @spec validate(map) :: {:ok, map} | {:error, String.t()}
  def validate(%{} = spec) do
    with {:ok, trigger} <- validate_trigger(spec["trigger"]),
         {:ok, conditions} <- validate_conditions(spec["conditions"] || []),
         {:ok, actions} <- validate_actions(spec["actions"]),
         {:ok, trigger} <- check_feed(trigger, actions),
         :ok <- check_page_actions(trigger, actions) do
      {:ok, %{"trigger" => trigger, "conditions" => conditions, "actions" => actions}}
    end
  end

  def validate(_), do: {:error, "must be a JSON object"}

  # A quick action (#4526) is a button on the card, not a rule: it has no
  # trigger, and a runner job needs a rule to belong to, so it can't queue one.
  @button_refused ~w(runner)

  @doc """
  Checks a quick action's spec (#4526): conditions and actions only, as a
  rule's, but no trigger and no `runner` action. Returns `{:ok, normalised}`
  (`%{"conditions" => …, "actions" => …}`) or `{:error, message}`.
  """
  @spec validate_button(map) :: {:ok, map} | {:error, String.t()}
  def validate_button(%{} = spec) do
    with {:ok, conditions} <- validate_conditions(spec["conditions"] || []),
         {:ok, actions} <- validate_actions(spec["actions"]),
         :ok <- check_button_actions(actions) do
      {:ok, %{"conditions" => conditions, "actions" => actions}}
    end
  end

  def validate_button(_), do: {:error, "must be a JSON object"}

  defp check_button_actions(actions) do
    case Enum.filter(actions, &Enum.member?(@button_refused, &1["type"])) do
      [] ->
        :ok

      _ ->
        {:error, "a quick action can't send a card to a runner: use an automation for that"}
    end
  end

  @doc "A sentence describing a quick action's spec (#4526), for the settings list."
  def button_summary(spec) do
    case conditions(spec) do
      [] ->
        {first, rest} = String.split_at(action_summary(actions(spec)), 1)
        String.upcase(first) <> rest <> "."

      conditions ->
        "If " <>
          Enum.map_join(conditions, " and ", &one_condition/1) <>
          ", " <> action_summary(actions(spec)) <> "."
    end
  end

  @doc """
  The vocabulary a quick action may use (#4526), as text for the prompt
  that writes one: the conditions and actions, without triggers or `runner`.
  """
  def button_catalogue do
    actions = Enum.reject(@actions, &Enum.member?(@button_refused, elem(&1, 0)))

    """
    CONDITIONS (optional, "conditions": [{"field": …, "op": …, "value": …}], all must hold):
      fields: #{Enum.join(@condition_fields, ", ")}
      ops: #{Enum.join(@condition_ops, ", ")}

    ACTIONS (one or more, "actions": [{"type": …, …}]):
    #{describe(actions)}
    """
  end

  defp validate_trigger(%{"type" => type} = trigger) when is_binary(type) do
    case List.keyfind(@triggers, type, 0) do
      nil ->
        {:error, "unknown trigger “#{type}”"}

      {_, required, optional, _} ->
        with {:ok, trigger} <- keep(trigger, required, optional, "trigger “#{type}”"),
             do: check_trigger(trigger)
    end
  end

  defp validate_trigger(_), do: {:error, "needs a trigger with a type"}

  defp check_trigger(%{"type" => "job_finished"} = trigger) do
    outcomes =
      trigger["outcome"]
      |> List.wrap()
      |> Enum.flat_map(&String.split(to_string(&1), ~r/[\s,]+/, trim: true))
      |> Enum.map(&String.downcase/1)
      |> Enum.uniq()

    pool = trigger["pool"] && trigger["pool"] |> to_string() |> String.downcase()

    cond do
      (unknown = outcomes -- @job_outcomes) != [] ->
        {:error,
         "trigger “job_finished” outcome “#{Enum.join(unknown, ", ")}” isn't one of " <>
           Enum.join(@job_outcomes, ", ")}

      pool && not Regex.match?(Slipdock.Runners.Runner.name_format(), pool) ->
        {:error, "trigger “job_finished” pool must be lower case letters, digits, - or _"}

      true ->
        {:ok,
         trigger
         |> Map.delete("outcome")
         |> Map.delete("pool")
         |> then(&if(outcomes == [], do: &1, else: Map.put(&1, "outcome", outcomes)))
         |> then(&if(pool, do: Map.put(&1, "pool", pool), else: &1))}
    end
  end

  defp check_trigger(%{"type" => "page_emailed", "how" => how} = trigger) do
    how = how |> to_string() |> String.trim() |> String.downcase()

    cond do
      Enum.member?(["any", "either", "both"], how) -> {:ok, Map.delete(trigger, "how")}
      Enum.member?(@page_email_hows, how) -> {:ok, Map.put(trigger, "how", how)}
      true -> {:error, "trigger “page_emailed” how must be new or added"}
    end
  end

  defp check_trigger(trigger), do: {:ok, trigger}

  @doc "What a `job_finished` trigger's outcome may name."
  def job_outcomes, do: @job_outcomes

  @doc "The actions a rule may take on a page that arrived by email."
  def page_actions, do: @page_actions

  # A page rule has no card to move, comment on or send to a runner: say so
  # when it is saved rather than failing every time mail comes in.
  defp check_page_actions(%{"type" => "page_emailed"}, actions) do
    case Enum.reject(actions, &Enum.member?(@page_actions, &1["type"])) do
      [] ->
        :ok

      refused ->
        {:error,
         "trigger “page_emailed” acts on a page, which can't " <>
           Enum.map_join(refused, ", ", & &1["type"]) <>
           " (it can #{Enum.join(@page_actions, ", ")})"}
    end
  end

  defp check_page_actions(_trigger, _actions), do: :ok

  defp check_feed(%{"type" => type} = trigger, actions) when type in @feed_types do
    if Enum.any?(actions, &(&1["type"] == "runner")),
      do: feed_flags(trigger, ~w(unassigned backfill)),
      else: {:error, "trigger “#{type}” needs a runner action: it keeps a runner pool busy"}
  end

  # Putting a card back on the rule's list only means something to a rule
  # that works the list top first: one that sends cards as they arrive would
  # send it again at once.
  defp check_feed(trigger, actions) do
    if Enum.any?(actions, &(is_integer(&1["requeue_stuck"]) and &1["requeue_stuck"] > 0)),
      do: {:error, "requeue_stuck is only for a list_top rule"},
      else: {:ok, trigger}
  end

  # A feed's yes/no options, from a form's strings too: unassigned, and
  # backfill (#2777), which sends only while the pool's ready-list and
  # Scheduled feeds have nothing they could start.
  defp feed_flags(trigger, []), do: {:ok, trigger}

  defp feed_flags(trigger, [key | keys]) do
    case Map.get(%{"true" => true, "false" => false}, trigger[key], trigger[key]) do
      nil -> feed_flags(trigger, keys)
      flag when is_boolean(flag) -> feed_flags(Map.put(trigger, key, flag), keys)
      _ -> {:error, "trigger “#{trigger["type"]}” #{key} must be true or false"}
    end
  end

  defp validate_conditions(conditions) when is_list(conditions) do
    Enum.reduce_while(conditions, {:ok, []}, fn condition, {:ok, acc} ->
      case validate_condition(condition) do
        {:ok, c} -> {:cont, {:ok, acc ++ [c]}}
        error -> {:halt, error}
      end
    end)
  end

  defp validate_conditions(_), do: {:error, "conditions must be a list"}

  defp validate_condition(%{"field" => field, "op" => op} = condition)
       when is_binary(field) and is_binary(op) do
    cond do
      not Enum.member?(@condition_fields, field) -> {:error, "unknown condition field “#{field}”"}
      not Enum.member?(@condition_ops, op) -> {:error, "unknown condition test “#{op}”"}
      true -> {:ok, %{"field" => field, "op" => op, "value" => coerce(condition["value"])}}
    end
  end

  defp validate_condition(_), do: {:error, "each condition needs a field and an op"}

  defp validate_actions(actions) when is_list(actions) and length(actions) > @max_actions,
    do: {:error, "a rule can have at most #{@max_actions} actions"}

  defp validate_actions(actions) when is_list(actions) and actions != [] do
    Enum.reduce_while(actions, {:ok, []}, fn action, {:ok, acc} ->
      case validate_action(action) do
        {:ok, a} -> {:cont, {:ok, acc ++ [a]}}
        error -> {:halt, error}
      end
    end)
  end

  defp validate_actions(_), do: {:error, "needs at least one action"}

  defp validate_action(%{"type" => type} = action) when is_binary(type) do
    type = Map.get(@action_aliases, type, type)
    action = Map.put(action, "type", type)

    case List.keyfind(@actions, type, 0) do
      nil ->
        {:error, "unknown action “#{type}”"}

      {_, required, optional, _} ->
        with {:ok, kept} <- keep(action, required, optional, "action “#{type}”"),
             do: check_action(kept)
    end
  end

  defp validate_action(_), do: {:error, "each action needs a type"}

  # A webhook's scheme and host are fixed when the rule is saved: placeholders
  # may fill in the path and query, never decide where the call goes. The
  # full check (DNS and all) happens again on every call.
  defp check_action(%{"type" => "webhook", "url" => url} = action) do
    url = to_string(url)
    sample = Regex.replace(~r/\{\{\s*[\w.]+\s*\}\}/u, url, "x")

    authority =
      case String.split(url, "://", parts: 2) do
        [_scheme, rest] -> rest |> String.split(["/", "?", "#"], parts: 2) |> hd()
        [_] -> url
      end

    if String.contains?(authority, "{{") do
      {:error, "action “webhook” can't use placeholders in the URL's host"}
    else
      case Slipdock.Egress.check_static(sample) do
        :ok -> {:ok, action}
        {:error, reason} -> {:error, "action “webhook” url #{reason}"}
      end
    end
  end

  defp check_action(%{"type" => "email", "to" => to} = action) do
    if length(List.wrap(to)) > @max_recipients do
      {:error, "action “email” can go to at most #{@max_recipients} addresses"}
    else
      {:ok, action}
    end
  end

  defp check_action(%{"type" => "runner"} = action) do
    format = Slipdock.Runners.Runner.name_format()
    action = Map.update!(action, "pool", &(&1 |> to_string() |> String.downcase()))
    action = Map.update(action, "kind", "claude", &(&1 |> to_string() |> String.downcase()))

    wait =
      Map.get(
        %{"true" => true, "false" => false},
        action["wait_while_doing"],
        action["wait_while_doing"]
      )

    action = if is_boolean(wait), do: Map.put(action, "wait_while_doing", wait), else: action
    requeue = requeue_stuck(action["requeue_stuck"])
    action = if is_integer(requeue), do: Map.put(action, "requeue_stuck", requeue), else: action
    max_requeue = Slipdock.Runners.Recovery.max_requeues()

    cond do
      not (is_nil(wait) or is_boolean(wait)) ->
        {:error, "action “runner” wait_while_doing must be true or false"}

      not (is_nil(requeue) or (is_integer(requeue) and Enum.member?(0..max_requeue, requeue))) ->
        {:error, "action “runner” requeue_stuck must be a whole number from 0 to #{max_requeue}"}

      not Regex.match?(format, action["pool"]) ->
        {:error, "action “runner” pool must be lower case letters, digits, - or _"}

      not Regex.match?(format, action["kind"]) ->
        {:error, "action “runner” kind must be lower case letters, digits, - or _"}

      prompt_bytes(action) > Slipdock.Automations.Runner.max_rule_prompt() ->
        {:error, prompt_too_long(action)}

      true ->
        {:ok, action}
    end
  end

  defp check_action(%{"type" => "set_colours"} = action) do
    given = Map.take(action, @colour_keys)
    names = Slipdock.Palette.names()

    bad =
      Enum.find(given, fn {_, v} ->
        not Enum.member?(["none" | names], String.downcase(to_string(v)))
      end)

    cond do
      given == %{} ->
        {:error,
         "action “set_colours” needs cover, border or one of border_top/right/bottom/left"}

      bad ->
        {key, value} = bad

        {:error,
         "action “set_colours” #{key} “#{value}” isn't a colour (#{Enum.join(names, ", ")} or none)"}

      true ->
        {:ok,
         Map.merge(action, Map.new(given, fn {k, v} -> {k, String.downcase(to_string(v))} end))}
    end
  end

  defp check_action(%{"type" => "set_profile", "profile" => profile} = action) do
    profile = profile |> to_string() |> String.trim() |> String.downcase()
    names = Slipdock.Profiles.names()

    if Enum.member?(["none" | names], profile),
      do: {:ok, Map.put(action, "profile", profile)},
      else:
        {:error,
         "action “set_profile” profile “#{profile}” isn't one of #{Enum.join(names, ", ")} or none"}
  end

  defp check_action(%{"type" => "set_paths"} = action) do
    mode = action |> Map.get("mode", "replace") |> to_string() |> String.downcase()
    paths = action["paths"] |> List.wrap() |> Enum.flat_map(&split_globs/1)

    cond do
      not Enum.member?(~w(replace add remove), mode) ->
        {:error, "action “set_paths” mode must be replace, add or remove"}

      paths == [] ->
        {:error, "action “set_paths” needs paths"}

      paths == ["none"] and mode != "replace" ->
        {:error, "action “set_paths” paths none only clears them (mode replace)"}

      true ->
        {:ok, action |> Map.put("paths", paths) |> Map.put("mode", mode)}
    end
  end

  defp check_action(action), do: {:ok, action}

  # A runner prompt is counted as the job gets it: without trailing whitespace,
  # and before the fixed text every job's prompt ends with, which the limit
  # leaves room for (#2910).
  defp prompt_bytes(action),
    do: action["prompt"] |> to_string() |> String.trim_trailing() |> byte_size()

  defp prompt_too_long(action) do
    max = Slipdock.Automations.Runner.max_rule_prompt()

    "action “runner” prompt is too long: #{prompt_bytes(action)} bytes, and at most #{max} fit " <>
      "(a job's prompt is at most #{Slipdock.Runners.limits().max_prompt}, and every job's " <>
      "ends with fixed text)"
  end

  defp split_globs(value),
    do: value |> to_string() |> String.split(~r/[\s,]+/, trim: true)

  defp requeue_stuck(nil), do: nil
  defp requeue_stuck(n) when is_integer(n), do: n

  defp requeue_stuck(text) when is_binary(text) do
    case Integer.parse(String.trim(text)) do
      {n, ""} -> n
      _ -> text
    end
  end

  defp requeue_stuck(other), do: other

  # Keeps the known keys of a trigger or action, checking the required ones
  # are there and not blank.
  defp keep(map, required, optional, what) do
    missing = Enum.filter(required, &blank?(map[&1]))

    if missing == [] do
      kept =
        for key <- required ++ optional, not blank?(map[key]), into: %{} do
          {key, coerce(map[key])}
        end

      {:ok, Map.put(kept, "type", map["type"])}
    else
      {:error, "#{what} needs #{Enum.join(missing, ", ")}"}
    end
  end

  defp blank?(nil), do: true
  defp blank?(""), do: true
  defp blank?([]), do: true
  defp blank?(_), do: false

  # Numbers the model wrote as strings are far commoner than strings that
  # happen to look like numbers, so "7" becomes 7.
  defp coerce(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, ""} -> n
      _ -> value
    end
  end

  defp coerce(value) when is_list(value), do: Enum.map(value, &coerce/1)
  defp coerce(value), do: value

  ## Summary ------------------------------------------------------------------

  @doc "A sentence describing the rule, for the rules list."
  def summary(spec) do
    "When " <>
      trigger_summary(spec["trigger"]) <>
      condition_summary(conditions(spec)) <>
      ", " <> action_summary(actions(spec)) <> "."
  end

  # One clause per trigger type, so no one function is over credo's limit.
  defp trigger_summary(%{"type" => "card_created"} = t),
    do: "a card is added" <> where(t["column"], "to")

  defp trigger_summary(%{"type" => "card_entered"} = t),
    do: "a card arrives" <> where(t["column"], "in")

  defp trigger_summary(%{"type" => "card_activity"}), do: "anything happens to a card"

  defp trigger_summary(%{"type" => "card_moved"} = t),
    do: "a card moves" <> where(t["from"], "out of") <> where(t["to"], "into")

  defp trigger_summary(%{"type" => "card_updated"} = t),
    do: "a card's " <> noun(to_string(t["field"] || "details")) <> " changes"

  defp trigger_summary(%{"type" => "card_completed"}), do: "a card is completed"
  defp trigger_summary(%{"type" => "card_reopened"}), do: "a card is reopened"
  defp trigger_summary(%{"type" => "card_archived"}), do: "a card is archived"
  defp trigger_summary(%{"type" => "card_woken"}), do: "a snoozed card wakes up"
  defp trigger_summary(%{"type" => "card_unblocked"}), do: "a card's last blocker is done"

  defp trigger_summary(%{"type" => "card_assigned"} = t),
    do: "a card is assigned" <> where(t["assignee"], "to")

  defp trigger_summary(%{"type" => "comment_added"}), do: "a card gets a comment"

  defp trigger_summary(%{"type" => "tag_added"} = t),
    do: "a card is tagged" <> where(t["tag"], "")

  defp trigger_summary(%{"type" => "flag_added"} = t) do
    "a card is flagged" <>
      if(Enum.member?([nil, "flagged"], t["flag"]), do: "", else: " as #{t["flag"]}")
  end

  defp trigger_summary(%{"type" => "card_emailed"} = t),
    do: "a card arrives by email" <> where(t["column"], "in")

  defp trigger_summary(%{"type" => "page_emailed"} = t) do
    case t["how"] do
      "new" -> "mail makes a page"
      "added" -> "mail adds to a page"
      _ -> "a page arrives by email"
    end <> where(t["folder"], "in")
  end

  defp trigger_summary(%{"type" => "job_finished"} = t) do
    "a#{if t["pool"], do: " #{t["pool"]}", else: ""} runner job ends" <>
      job_outcome_summary(t["outcome"])
  end

  defp trigger_summary(%{"type" => "health_flagged"} = t) do
    "the health monitor flags something stuck" <>
      if(t["detector"], do: " (#{t["detector"]})", else: "")
  end

  defp trigger_summary(%{"type" => "card_stale"} = t),
    do: "a card goes #{t["days"]} days untouched" <> where(t["column"], "in")

  defp trigger_summary(%{"type" => "card_due_soon"} = t),
    do: "a card is due within #{due_window(t)}"

  defp trigger_summary(%{"type" => "card_overdue"} = t),
    do: "a card is overdue" <> by_days(t["by_days"])

  defp trigger_summary(%{"type" => "card_starts_soon"} = t),
    do: "a card starts within #{t["within_days"] || 1} days"

  defp trigger_summary(%{"type" => "schedule"} = t),
    do: "the clock reaches #{t["at"] || "09:00"}" <> weekday(t["weekday"])

  defp trigger_summary(%{"type" => "list_top"} = t) do
    "nothing it sent is still open, take the top #{unassigned(t)}card of #{t["column"]}" <>
      backfill(t)
  end

  defp trigger_summary(%{"type" => other}), do: other
  defp trigger_summary(_), do: "something happens"

  defp job_outcome_summary(nil), do: ""

  defp job_outcome_summary(outcomes) do
    words = %{
      "done" => "done",
      "failed" => "failed",
      "cancelled" => "cancelled",
      "timeout" => "timed out",
      "parked" => "parked on a question",
      "requeued" => "its card put back",
      "gave_up" => "its card given up on"
    }

    phrases = Enum.map(List.wrap(outcomes), &Map.get(words, &1, &1))

    case Enum.split(phrases, -1) do
      {[], [one]} -> " " <> one
      {rest, [last]} -> " " <> Enum.join(rest, ", ") <> " or " <> last
    end
  end

  defp unassigned(%{"unassigned" => true}), do: "unassigned "
  defp unassigned(_), do: ""

  defp backfill(%{"backfill" => true}),
    do: " only when To Do and Scheduled have nothing this pool could start"

  defp backfill(_), do: ""

  defp due_window(%{"within_hours" => h}) when is_integer(h), do: "#{h} hours"
  defp due_window(%{"within_days" => d}) when is_integer(d), do: "#{d} days"
  defp due_window(_), do: "24 hours"

  defp by_days(n) when is_integer(n) and n > 0, do: " by #{n} days"
  defp by_days(_), do: ""

  defp weekday(n) when is_integer(n) and n in 1..7,
    do: " on #{Enum.at(~w(Monday Tuesday Wednesday Thursday Friday Saturday Sunday), n - 1)}"

  defp weekday(_), do: ""

  defp where(nil, _), do: ""
  defp where(value, ""), do: " #{value}"
  defp where(value, preposition), do: " #{preposition} #{value}"

  defp condition_summary([]), do: ""

  defp condition_summary(conditions),
    do: " and " <> Enum.map_join(conditions, " and ", &one_condition/1)

  # Each condition as words a person would use (#1699): "it is still open",
  # "it is tagged bug", "its priority is high" — never the field and value
  # side by side ("completed is false").
  @yes_no %{
    "completed" => {"it is completed", "it is still open"},
    "archived" => {"it is archived", "it isn't archived"},
    "blocked" => {"it is blocked", "it isn't blocked"},
    "has_due_date" => {"it has a due date", "it has no due date"},
    "has_assignee" => {"it is assigned to someone", "nobody is assigned to it"},
    "has_doc" => {"it has a wiki page", "it has no wiki page"}
  }

  defp one_condition(%{"field" => field, "op" => op, "value" => value})
       when is_map_key(@yes_no, field) and op in ["is", "is_not"] do
    {yes, no} = @yes_no[field]
    if truthy?(value) == (op == "is"), do: yes, else: no
  end

  defp one_condition(%{"field" => field, "op" => op})
       when is_map_key(@yes_no, field) and op in ["is_set", "is_not_set"] do
    {yes, no} = @yes_no[field]
    if op == "is_set", do: yes, else: no
  end

  defp one_condition(%{"field" => field, "op" => op, "value" => value})
       when field in ["column", "tag", "flag", "assignee", "card"] do
    {verb, show} =
      case field do
        "column" -> {"in", &list_or/1}
        "tag" -> {"tagged", &list_or/1}
        "flag" -> {"flagged", &list_or/1}
        "assignee" -> {"assigned to", &list_or/1}
        "card" -> {"card", &card_refs/1}
      end

    case op do
      op when op in ["is", "any_of"] -> "it is #{verb} #{show.(value)}"
      op when op in ["is_not", "none_of"] -> "it isn't #{verb} #{show.(value)}"
      "is_set" -> set_phrase(field, true)
      "is_not_set" -> set_phrase(field, false)
      other -> "its #{noun(field)} #{op_phrase(other, value)}"
    end
  end

  defp one_condition(%{"field" => "percent_complete", "op" => op, "value" => value})
       when op in ["gt", "lt"] do
    "it is #{if op == "gt", do: "more", else: "less"} than #{value}% done"
  end

  defp one_condition(%{"field" => "age_days", "op" => op, "value" => value})
       when op in ["gt", "lt", "older_than_days"] do
    "it is #{if op == "lt", do: "less", else: "more"} than #{value} days old"
  end

  defp one_condition(%{"field" => field, "op" => op, "value" => value}) do
    "its #{noun(field)} #{op_phrase(op, value)}"
  end

  defp op_phrase(op, value) do
    case op do
      "is" -> "is #{list(value)}"
      "is_not" -> "isn't #{list(value)}"
      "contains" -> "contains “#{value}”"
      "not_contains" -> "doesn't contain “#{value}”"
      "any_of" -> "is #{list_or(value)}"
      "none_of" -> "isn't #{list_or(value)}"
      "is_set" -> "is set"
      "is_not_set" -> "isn't set"
      "before" -> "is before #{value}"
      "after" -> "is after #{value}"
      "within_days" -> "is within #{value} days"
      "older_than_days" -> "is more than #{value} days ago"
      "gt" -> "is more than #{value}"
      "lt" -> "is less than #{value}"
      other -> "#{String.replace(other, "_", " ")} #{list(value)}"
    end
  end

  defp set_phrase("column", _), do: "it is in a list"
  defp set_phrase("tag", true), do: "it has a tag"
  defp set_phrase("tag", false), do: "it has no tags"
  defp set_phrase("flag", true), do: "it has a flag"
  defp set_phrase("flag", false), do: "it has no flags"
  defp set_phrase("assignee", true), do: "it is assigned to someone"
  defp set_phrase("assignee", false), do: "nobody is assigned to it"
  defp set_phrase("card", _), do: "it is any card"

  defp noun("due_date"), do: "due date"
  defp noun("start_date"), do: "start date"
  defp noun("percent_complete"), do: "progress"
  defp noun("age_days"), do: "age in days"
  defp noun("verify_state"), do: "verification"
  defp noun(field), do: String.replace(field, "_", " ")

  defp truthy?(value), do: Enum.member?([true, "true", "yes", 1, "1"], value)

  defp card_refs(value), do: value |> List.wrap() |> Enum.map(&"##{&1}") |> or_join()
  defp list_or(value), do: value |> List.wrap() |> Enum.map(&to_string/1) |> or_join()

  defp or_join([one]), do: one

  defp or_join(items) do
    {rest, [last]} = Enum.split(items, -1)
    Enum.join(rest, ", ") <> " or " <> last
  end

  defp action_summary(actions), do: Enum.map_join(actions, ", then ", &one_action/1)

  # One clause per action type, so no one function is over credo's limit.
  defp one_action(%{"type" => "set_bar"} = a),
    do: if(a["bar"] == "none", do: "clear its bar", else: "set its bar")

  defp one_action(%{"type" => "set_paths"} = a), do: paths_summary(a["mode"], a["paths"])

  defp one_action(%{"type" => "set_profile", "profile" => "none"}), do: "clear its profile"
  defp one_action(%{"type" => "set_profile"} = a), do: "set its profile to #{a["profile"]}"

  defp one_action(%{"type" => "email"} = a), do: "email #{list(a["to"])}"
  defp one_action(%{"type" => "notify_assignee"}), do: "email the assignee"

  defp one_action(%{"type" => "alert"} = a),
    do: "raise #{article(a["severity"] || "info")} alert"

  defp one_action(%{"type" => "move_card"} = a), do: "move it to #{a["column"]}"
  defp one_action(%{"type" => "set_priority"} = a), do: "set its priority to #{a["priority"]}"
  defp one_action(%{"type" => "set_colours"} = a), do: "colour it " <> colours_summary(a)
  defp one_action(%{"type" => "add_tags"} = a), do: "tag it #{list(a["tags"])}"
  defp one_action(%{"type" => "remove_tags"} = a), do: "untag #{list(a["tags"])}"
  defp one_action(%{"type" => "add_flags"} = a), do: flag_phrase(a["flags"])
  defp one_action(%{"type" => "remove_flags"} = a), do: unflag_phrase(a["flags"])
  defp one_action(%{"type" => "assign"} = a), do: "assign it to #{a["assignee"]}"
  defp one_action(%{"type" => "unassign"}), do: "unassign it"
  defp one_action(%{"type" => "comment"}), do: "comment on it"
  defp one_action(%{"type" => "set_due_date"} = a), do: "set its due date #{due_target(a)}"
  defp one_action(%{"type" => "clear_due_date"}), do: "clear its due date"
  defp one_action(%{"type" => "complete_card"}), do: "complete it"
  defp one_action(%{"type" => "reopen_card"}), do: "reopen it"
  defp one_action(%{"type" => "archive_card"}), do: "archive it"

  defp one_action(%{"type" => "add_checklist_items"} = a),
    do: "add #{length(List.wrap(a["items"]))} checklist items"

  defp one_action(%{"type" => "create_card"} = a) do
    if(a["title"], do: "create “#{a["title"]}”", else: "create a card") <>
      where(a["column"], "in")
  end

  defp one_action(%{"type" => "create_page"} = a),
    do: "start a wiki page" <> page_title(a["title"])

  defp one_action(%{"type" => "webhook"} = a),
    do: "#{String.upcase(to_string(a["method"] || "post"))} #{a["url"]}"

  defp one_action(%{"type" => "log"}), do: "note it in the activity log"

  defp one_action(%{"type" => "garden"}),
    do: "look the board over for tidy-ups and raise an alert"

  defp one_action(%{"type" => "runner"} = a) do
    "send it to the #{a["pool"]} runners (#{a["kind"] || "claude"})" <>
      if(a["wait_while_doing"] == true, do: " once nothing is in progress", else: "") <>
      requeue_summary(a["requeue_stuck"])
  end

  defp one_action(%{"type" => other}), do: other

  # "flagged" is the plain flag: on its own it is "flag it", not "flag it
  # flagged". Beside named flags it reads as one more of them.
  defp flag_phrase(flags) do
    case List.wrap(flags) do
      ["flagged"] -> "flag it"
      flags -> "flag it as #{and_join(flags)}"
    end
  end

  defp unflag_phrase(flags) do
    case List.wrap(flags) do
      ["flagged"] -> "clear its flag"
      [one] -> "clear its #{one} flag"
      flags -> "clear its #{and_join(flags)} flags"
    end
  end

  defp and_join([one]), do: one

  defp and_join(items) do
    {rest, [last]} = Enum.split(items, -1)
    Enum.join(rest, ", ") <> " and " <> last
  end

  defp colours_summary(a) do
    edges =
      for key <- ~w(border_top border_right border_bottom border_left), a[key] do
        "#{String.replace_prefix(key, "border_", "")} edge #{a[key]}"
      end

    [
      a["cover"] && "cover #{a["cover"]}",
      a["border"] && "every edge #{a["border"]}"
      | edges
    ]
    |> Enum.filter(& &1)
    |> Enum.join(", ")
  end

  defp paths_summary(_mode, ["none"]), do: "clear its paths"
  defp paths_summary("add", paths), do: "add #{list(paths)} to its paths"
  defp paths_summary("remove", paths), do: "take #{list(paths)} off its paths"
  defp paths_summary(_mode, paths), do: "set its paths to #{list(paths)}"

  defp requeue_summary(1), do: ", putting back a card its job leaves in progress once"

  defp requeue_summary(n) when is_integer(n) and n > 1,
    do: ", putting back a card its job leaves in progress up to #{n} times"

  defp requeue_summary(_), do: ""

  defp page_title(nil), do: " for it"
  defp page_title(title), do: " “#{title}” for it"

  defp article(severity) when severity in ["info", "urgent"], do: "an #{severity}"
  defp article(severity), do: "a #{severity}"

  defp due_target(%{"date" => date}) when is_binary(date), do: "to #{date}"
  defp due_target(%{"in_days" => n}) when is_integer(n), do: "to #{n} days from now"
  defp due_target(_), do: "to today"

  defp list(value) when is_list(value), do: Enum.map_join(value, ", ", &to_string/1)
  defp list(value), do: to_string(value)

  ## Catalogue ----------------------------------------------------------------

  @doc """
  The whole vocabulary as data: what the API serves, what the agent guide
  lists, and what `catalogue/0` renders. One source, so a rule written
  against the documentation is a rule the runner can run.
  """
  def vocabulary do
    %{
      triggers:
        Enum.map(@event_triggers, &entry(&1, false)) ++
          Enum.map(@scheduled_triggers, &entry(&1, true)) ++
          Enum.map(@feed_triggers, &(&1 |> entry(false) |> Map.put(:feed, true))),
      condition_fields: @condition_fields,
      condition_ops: @condition_ops,
      actions: Enum.map(@actions, &entry(&1, nil)),
      placeholders: @placeholders,
      scopes: ["board", "tree"],
      severities: ["info", "warning", "urgent"]
    }
  end

  defp entry({type, required, optional, blurb}, scheduled) do
    %{type: type, required: required, optional: optional, description: blurb}
    |> then(&if(is_nil(scheduled), do: &1, else: Map.put(&1, :scheduled, scheduled)))
  end

  @doc "The placeholders action text may use."
  def placeholders, do: @placeholders

  @doc """
  The vocabulary as text, for the prompt that turns plain language into a
  spec and for the help shown beside the composer.
  """
  def catalogue do
    """
    TRIGGERS (exactly one, as "trigger": {"type": …, …}) — events:
    #{describe(@event_triggers)}

    TRIGGERS — driven by the clock, checked every few minutes:
    #{describe(@scheduled_triggers)}

    TRIGGERS — keeping a runner pool busy, one card at a time:
    #{describe(@feed_triggers)}

    CONDITIONS (optional, "conditions": [{"field": …, "op": …, "value": …}], all must hold):
      fields: #{Enum.join(@condition_fields, ", ")}
      ops: #{Enum.join(@condition_ops, ", ")}

    ACTIONS (one or more, "actions": [{"type": …, …}]):
    #{describe(@actions)}
    """
  end

  defp describe(entries) do
    Enum.map_join(entries, "\n", fn {type, required, optional, blurb} ->
      keys = Enum.map(required, &"#{&1} (required)") ++ optional
      keys = if keys == [], do: "", else: " — keys: " <> Enum.join(keys, ", ")
      "  - #{type}: #{blurb}#{keys}"
    end)
  end
end

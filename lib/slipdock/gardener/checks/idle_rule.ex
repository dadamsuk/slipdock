defmodule Slipdock.Gardener.Checks.IdleRule do
  @moduledoc """
  Handbook rules nothing has cited lately (#4956): a loop has to be able to
  subtract. Findings become rules by recurrence, so the handbook only grows;
  this check proposes taking one away.

  A rule is proposed for retiring when it is older than `days` days (90
  unless the board says otherwise) and, in the last `days`, nothing cited
  it:

    * no verifier rejection broke it (`Slipdock.Quality.rule_citations/2`,
      the rejections `by_rule` counts);
    * no finding names it, in its text or as the rule it proposes (a
      finding's `updated_at`, so a repeat of it counts);
    * no `Handbook:` line names it, in a card's comment or its evidence
      (`Slipdock.Handbook.gate_line/1`).

  A `must` rule whose check is a test is never proposed: the test is its
  citation. A rule's age is the oldest revision of its page that has its
  `**ID**`, or the page's creation when none has.

  The fix moves the rule's line (and the lines continuing it) out of the
  page's `## Rules` into its `## Retired` section, made after `## Rules`
  when the page has none. The id stays on the page, so it is never used
  again (W-2370). Both are `edit_section` steps, so only a person decides
  one, on the Tidy-up page (`Gardener.person_only?/1`).

  Dismissing one keeps the rule, and it is not proposed again for `days`
  days: the check skips a rule dismissed within the window, and the last
  dismissal is part of the finding's state, so it can be proposed afresh
  after. The state holds the page's Rules and Retired sections too, so a
  suggestion made stale by an edit there is found again against the page as
  it is (`Gardener.apply/3` re-runs this check after applying one). Off on a
  board without a handbook.
  """
  @behaviour Slipdock.Gardener.Check

  import Ecto.Query

  alias Slipdock.Boards.{Card, Comment}
  alias Slipdock.Findings.Finding
  alias Slipdock.Gardener.Checks.RuleChanged
  alias Slipdock.Gardener.{HandbookNote, Steps, Suggestion}
  alias Slipdock.Handbook
  alias Slipdock.Handbook.Rules
  alias Slipdock.Repo
  alias Slipdock.Wiki.{Revision, Section}

  @key "idle_rule"

  @impl true
  def key, do: @key
  @impl true
  def label, do: "Rules nothing has cited"
  @impl true
  def defaults, do: %{"enabled" => true, "days" => 90}

  @impl true
  def find(ctx, settings) do
    with %{} = handbook <- HandbookNote.handbook(ctx),
         [_ | _] = rules <- candidates(handbook) do
      days = settings["days"]
      pages = Map.new(handbook.pages, &{&1.code, &1})

      seen = %{
        since: DateTime.add(ctx.now, -days * 86_400, :second),
        cited: citations(ctx, MapSet.new(rules, & &1.id)),
        dismissed: dismissed(ctx.board.id)
      }

      for rule <- rules,
          page = pages[rule.page],
          page != nil,
          idle?(rule, page, seen),
          finding = finding(page, rule, seen.cited[rule.id], seen.dismissed[rule.id], days),
          finding != nil,
          do: finding
    else
      _ -> []
    end
  end

  # Nothing cited it, nobody dismissed it, and it was there, in the window.
  defp idle?(rule, page, %{since: since} = seen) do
    not recent?(seen.cited[rule.id], since) and
      not recent?(seen.dismissed[rule.id], since) and
      not recent?(introduced_at(page, rule.id), since)
  end

  # Every rule but a `must` with a test as its check.
  defp candidates(handbook) do
    handbook
    |> Rules.rules()
    |> Enum.reject(&(&1.severity == "must" and &1.check != "judgement"))
  end

  defp recent?(nil, _since), do: false
  defp recent?({at, _source}, since), do: recent?(at, since)
  defp recent?(%DateTime{} = at, since), do: DateTime.compare(at, since) != :lt

  ## How old a rule is ------------------------------------------------------------

  defp introduced_at(page, id) do
    from(r in Revision,
      where: r.page_id == ^page.id and like(r.body, ^"%**#{id}**%"),
      order_by: [asc: r.inserted_at, asc: r.id],
      limit: 1,
      select: r.inserted_at
    )
    |> Repo.one()
    |> Kernel.||(page.inserted_at)
  end

  ## What cited it ----------------------------------------------------------------

  @doc false
  # rule id => {when it was last cited, by what}, for the ids in `ids`,
  # over the boards of the run.
  def citations(ctx, ids) do
    [
      ctx.board_ids |> Slipdock.Quality.rule_citations(ctx.now) |> tag("a rejection"),
      finding_citations(ctx.board_ids),
      handbook_line_citations(ctx.board_ids)
    ]
    |> Enum.flat_map(&Map.to_list/1)
    |> Enum.filter(fn {id, _} -> MapSet.member?(ids, id) end)
    |> Enum.reduce(%{}, fn {id, cite}, acc -> Map.update(acc, id, cite, &later(&1, cite)) end)
  end

  defp tag(map, source), do: Map.new(map, fn {id, at} -> {id, {at, source}} end)

  defp later({a, _} = x, {b, _} = y), do: if(DateTime.compare(a, b) == :lt, do: y, else: x)

  defp finding_citations(board_ids) do
    from(f in Finding,
      where: f.board_id in ^board_ids,
      where: fragment("? ~ '[A-Za-z]-[0-9]'", f.text) or not is_nil(f.proposed_rule),
      select: {f.text, f.proposed_rule, f.updated_at}
    )
    |> Repo.all()
    |> Enum.flat_map(fn {text, proposed, at} ->
      for id <- Enum.uniq(rule_ids(text) ++ rule_ids(proposed)), do: {id, at}
    end)
    |> latest("a finding")
  end

  defp handbook_line_citations(board_ids) do
    comments =
      from(cm in Comment,
        join: c in Card,
        on: c.id == cm.card_id,
        where: c.board_id in ^board_ids and ilike(cm.body, "%handbook:%"),
        select: {cm.body, cm.inserted_at}
      )
      |> Repo.all()

    evidence =
      from(c in Card,
        where: c.board_id in ^board_ids and ilike(c.evidence, "%handbook:%"),
        select: {c.evidence, coalesce(c.verify_at, c.updated_at)}
      )
      |> Repo.all()

    (comments ++ evidence)
    |> Enum.flat_map(fn {text, at} ->
      for id <- text |> Handbook.gate_line() |> rule_ids(), do: {id, at}
    end)
    |> latest("a Handbook line")
  end

  defp latest(pairs, source) do
    Enum.reduce(pairs, %{}, fn {id, at}, acc ->
      Map.update(acc, id, {at, source}, &later(&1, {at, source}))
    end)
  end

  @doc false
  # The rule ids `text` names (`UX-4`, `ARCH-12`), upper-cased.
  def rule_ids(nil), do: []

  def rule_ids(text) do
    ~r/(?<![A-Za-z0-9-])([A-Za-z][A-Za-z0-9]*-[0-9]+)(?![0-9])/u
    |> Regex.scan(text, capture: :all_but_first)
    |> Enum.map(fn [id] -> String.upcase(id) end)
    |> Enum.uniq()
  end

  # rule id => when a person last dismissed a suggestion to retire it.
  defp dismissed(board_id) do
    from(s in Suggestion,
      where: s.board_id == ^board_id and s.check == @key and s.state == "dismissed",
      where: not is_nil(s.decided_at),
      select: {s.subject, s.decided_at}
    )
    |> Repo.all()
    |> Enum.flat_map(fn
      {%{"rule" => id}, at} when is_binary(id) -> [{id, at}]
      _ -> []
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {id, ats} -> {id, Enum.max(ats, DateTime)} end)
  end

  ## The suggestion -------------------------------------------------------------------

  defp finding(page, rule, cited, dismissed_at, days) do
    with {rules_path, rules_text} <- RuleChanged.rules_section(page.body),
         {:ok, kept, moved} <- take_rule(rules_text, rule.id) do
      retired = retired_section(page.body)
      last = last_citation(cited)
      moved = moved <> " *(retired by the gardener: #{last})*"

      %{
        subject: %{"pages" => [page.id], "rule" => rule.id},
        state:
          {rule.id, Steps.section_hash(rules_text),
           retired && Steps.section_hash(elem(retired, 1)),
           dismissed_at && DateTime.to_iso8601(dismissed_at)},
        proposal: steps(page, rules_path, rules_text, kept, retired, moved),
        explanation:
          "#{rule.id} (#{rule.severity}) on #{HandbookNote.name(page)} has not been cited in " <>
            "#{days} days, by a rejection, a finding or a Handbook line: #{last}. " <>
            "Apply moves it to the page's Retired section, keeping its id; " <>
            "Dismiss keeps it, and it is not proposed again for #{days} days"
      }
    else
      _ -> nil
    end
  end

  defp last_citation(nil), do: "never cited"

  defp last_citation({at, source}),
    do: "last cited #{Date.to_iso8601(DateTime.to_date(at))}, by #{source}"

  defp steps(page, rules_path, rules_text, kept, nil, moved) do
    [
      edit(
        page,
        rules_path,
        rules_text,
        String.trim_trailing(kept) <> "\n\n## Retired\n\n" <> moved
      )
    ]
  end

  defp steps(page, rules_path, rules_text, kept, {retired_path, retired_text}, moved) do
    [
      edit(page, rules_path, rules_text, kept),
      edit(page, retired_path, retired_text, append_item(retired_text, moved))
    ]
  end

  defp edit(page, path, before, body),
    do: %{
      "op" => "edit_section",
      "page" => page.id,
      "section" => path,
      "body" => body,
      "base" => Steps.section_hash(before)
    }

  defp append_item(text, item) do
    text = String.trim_trailing(text)
    last = text |> String.split("\n") |> List.last()
    sep = if Regex.match?(~r/^\s*([-*+]\s|[ \t]+\S)/, last), do: "\n", else: "\n\n"
    text <> sep <> item
  end

  @doc false
  # Splits the rule `id`'s item (its line and the indented lines continuing
  # it) out of a Rules section's text: `{:ok, what is left, the item}`, or
  # `:error` when the section has no such item.
  def take_rule(text, id) do
    lines = String.split(text, "\n")
    start = Regex.compile!("^\\s*[-*+]\\s+\\*\\*#{Regex.escape(id)}\\*\\*")

    case Enum.find_index(lines, &Regex.match?(start, &1)) do
      nil ->
        :error

      i ->
        {before, [first | rest]} = Enum.split(lines, i)
        {more, after_} = Enum.split_while(rest, &Regex.match?(~r/^[ \t]+\S/, &1))
        {:ok, Enum.join(before ++ after_, "\n"), Enum.join([first | more], "\n")}
    end
  end

  # The page's `## Retired` section, as {its path, its text}, or nil.
  defp retired_section(body) do
    with %{path: path} <-
           body
           |> Section.headings()
           |> Enum.find(&(&1.level == 2 and String.downcase(String.trim(&1.title)) == "retired")),
         {:ok, text} <- Section.read(body, path) do
      {path, text}
    else
      _ -> nil
    end
  end
end

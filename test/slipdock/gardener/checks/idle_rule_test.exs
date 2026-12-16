defmodule Slipdock.Gardener.Checks.IdleRuleTest do
  @moduledoc """
  Rules nothing has cited in 90 days (#4956): one suggestion per idle rule,
  naming it, its page and its last citation; a rejection, a finding or a
  Handbook line in the window keeps a rule; a `must` with a test is never
  proposed. Applying moves the rule to the page's Retired section, keeping
  its id; dismissing holds it back for 90 days.
  """
  use Slipdock.DataCase, async: true

  import Ecto.Query
  import Slipdock.Fixtures
  import Slipdock.GardenerHelpers

  alias Slipdock.{Actor, Gardener, Handbook, Repo, Wiki}
  alias Slipdock.Boards.{Card, Comment}
  alias Slipdock.Findings.Finding
  alias Slipdock.Gardener.Checks.IdleRule
  alias Slipdock.Gardener.{Settings, Suggestion}
  alias Slipdock.Handbook.Rules
  alias Slipdock.Wiki.{Page, Revision}

  @rules """
  - **ARCH-1** should · judgement · Keep modules short.
  - **ARCH-2** must · judgement · Contexts never call each other's Repo.
  - **ARCH-3** must · test/app/boundary_test.exs · No cycles between contexts.
  """

  setup do
    user = user_fixture()
    board = board_fixture(%{}, owner: user)
    [_backlog, todo | _] = board.columns
    {:ok, _} = Handbook.install(user, board)
    %{user: user, board: board, todo: todo}
  end

  defp arch(board), do: Enum.find(Handbook.find(board).pages, &(&1.title == "Architecture"))

  defp set_body(board, user, body) do
    {:ok, page} = Wiki.update_page(arch(board), %{"body" => body}, user: user, via: "web")
    page
  end

  defp set_rules(board, user, rules \\ @rules, tail \\ "") do
    set_body(board, user, "# Architecture\n\nHow it fits.\n\n## Rules\n\n" <> rules <> tail)
  end

  # The page and every revision of it `days` old.
  defp age_page(page, days) do
    at = ago(days)
    Repo.update_all(from(r in Revision, where: r.page_id == ^page.id), set: [inserted_at: at])
    Repo.update_all(from(p in Page, where: p.id == ^page.id), set: [inserted_at: at])
  end

  defp ago(days), do: DateTime.add(DateTime.utc_now(:second), -days * 86_400, :second)

  defp ids(findings), do: Enum.map(findings, & &1.subject["rule"])

  defp comment!(card, body, at),
    do: Repo.insert!(%Comment{card_id: card.id, body: body, inserted_at: at, updated_at: at})

  defp run(board, opts \\ []) do
    {:ok, _} = Gardener.run(board, Keyword.merge([only: ["idle_rule"]], opts))
    Gardener.list_open(board, check: "idle_rule")
  end

  defp by_rule(suggestions, id), do: Enum.find(suggestions, &(&1.subject["rule"] == id))

  test "a board without a handbook finds nothing", %{user: user} do
    bare = board_fixture(%{"name" => "Bare"}, owner: user)
    page = page_fixture(bare, %{"body" => "## Rules\n\n" <> @rules}, user: user)
    age_page(page, 200)
    assert find(IdleRule, bare) == []
  end

  test "a rule under 90 days old is not proposed", %{user: user, board: board} do
    page = set_rules(board, user)
    age_page(page, 80)
    assert find(IdleRule, board) == []
  end

  test "an old rule nothing cited is proposed, naming its id, page and last citation; a must with a test never is",
       %{user: user, board: board} do
    page = set_rules(board, user)
    age_page(page, 100)

    found = find(IdleRule, board)
    assert Enum.sort(ids(found)) == ["ARCH-1", "ARCH-2"]

    one = Enum.find(found, &(&1.subject["rule"] == "ARCH-1"))
    assert one.subject["pages"] == [page.id]
    assert one.explanation =~ "ARCH-1 (should) on “Architecture” (#{page.code})"
    assert one.explanation =~ "never cited"
  end

  test "a rule's age is from the first revision that has it, not the page's",
       %{user: user, board: board} do
    page = set_rules(board, user)
    age_page(page, 200)

    set_rules(board, user, @rules <> "- **ARCH-4** should · judgement · New one.\n")
    refute Enum.member?(ids(find(IdleRule, board)), "ARCH-4")
    assert Enum.member?(ids(find(IdleRule, board)), "ARCH-1")
  end

  test "a rejection that broke it within 90 days keeps it; an older one is its last citation",
       %{user: user, board: board, todo: todo} do
    age_page(set_rules(board, user), 200)
    card = card_fixture(todo, %{"title" => "Work"})

    comment!(card, "**Rejected** by checker.\n\nwhy\n\nChecks:\n\n- ARCH-1: broken", ago(30))
    comment!(card, "**Rejected** by checker.\n\nwhy\n\nChecks:\n\n- ARCH-2: broken", ago(120))

    found = find(IdleRule, board)
    assert ids(found) == ["ARCH-2"]
    [two] = found

    assert two.explanation =~
             "last cited #{Date.to_iso8601(DateTime.to_date(ago(120)))}, by a rejection"
  end

  test "a finding naming it, or the rule a finding proposes, keeps it",
       %{user: user, board: board} do
    age_page(set_rules(board, user), 200)

    Repo.insert!(%Finding{
      board_id: board.id,
      kind: "gotcha",
      source: "agent",
      text: "arch-1 bites when modules grow"
    })

    Repo.insert!(%Finding{
      board_id: board.id,
      kind: "rule",
      source: "agent",
      text: "keep contexts apart",
      proposed_rule: "ARCH-2"
    })

    assert find(IdleRule, board) == []

    # A finding older than the window is only the last citation.
    Repo.update_all(Finding, set: [updated_at: ago(100)])
    [one | _] = find(IdleRule, board) |> Enum.sort_by(& &1.subject["rule"])
    assert one.explanation =~ "by a finding"
  end

  test "a Handbook line naming it, in a comment or a card's evidence, keeps it; elsewhere in a comment doesn't",
       %{user: user, board: board, todo: todo} do
    age_page(set_rules(board, user), 200)
    card = card_fixture(todo, %{"title" => "Work"})

    comment!(card, "**Done.**\n\n- Handbook: no change (kept ARCH-1)", ago(5))
    comment!(card, "We talked about ARCH-2 today.", ago(5))
    assert ids(find(IdleRule, board)) == ["ARCH-2"]

    Repo.update_all(from(c in Card, where: c.id == ^card.id),
      set: [evidence: "Built.\n\nHandbook: updated W-1 §Rules (ARCH-2)", verify_at: ago(3)]
    )

    assert find(IdleRule, board) == []
  end

  test "applying moves the rule to a new Retired section, keeping its id; only a person can",
       %{user: user, board: board} do
    age_page(set_rules(board, user, @rules, "\n## Notes\n\nKeep.\n"), 200)

    open = run(board)
    s = by_rule(open, "ARCH-1")
    assert Gardener.person_only?(s)
    assert {:error, _} = Gardener.apply(s, user, actor: Actor.runner(user, 1))

    assert {:ok, _} = Gardener.apply(s, user, actor: Actor.web(user))
    page = Wiki.get_page(arch(board).id)

    {rules, _} = Rules.parse_page(page)
    assert Enum.map(rules, & &1.id) == ["ARCH-2", "ARCH-3"]

    assert {:ok, retired} = Wiki.Section.read(page.body, "Architecture/Retired")
    assert retired =~ "- **ARCH-1** should · judgement · Keep modules short."
    assert retired =~ "retired by the gardener: never cited"
    assert page.body =~ "## Notes\n\nKeep."

    # The id is still on the page, so the duplicate check would catch its reuse.
    assert length(String.split(page.body, "**ARCH-1**")) == 2
  end

  test "applying appends to an existing Retired section, and the others on the page still apply",
       %{user: user, board: board} do
    tail = "\n## Retired\n\n- **ARCH-0** should · judgement · Gone.\n"
    age_page(set_rules(board, user, @rules, tail), 200)

    open = run(board)
    assert {:ok, _} = Gardener.apply(by_rule(open, "ARCH-1"), user, actor: Actor.web(user))

    # The other suggestion on the page was refreshed against the edited sections.
    [two] = Gardener.list_open(board, check: "idle_rule")
    assert two.subject["rule"] == "ARCH-2"
    assert {:ok, _} = Gardener.apply(two, user, actor: Actor.web(user))

    page = Wiki.get_page(arch(board).id)
    {rules, _} = Rules.parse_page(page)
    assert Enum.map(rules, & &1.id) == ["ARCH-3"]

    {:ok, retired} = Wiki.Section.read(page.body, "Architecture/Retired")
    assert retired =~ ~r/ARCH-0.*\n- \*\*ARCH-1\*\*.*\n- \*\*ARCH-2\*\*/
    assert length(Regex.scan(~r/^## Retired/m, page.body)) == 1
  end

  test "undoing puts the rule back in Rules", %{user: user, board: board} do
    page = set_rules(board, user)
    age_page(page, 200)
    before = Wiki.get_page(page.id).body

    {:ok, s} = Gardener.apply(by_rule(run(board), "ARCH-1"), user, actor: Actor.web(user))
    assert {:ok, _} = Gardener.undo(s, user, actor: Actor.web(user))
    assert Wiki.get_page(page.id).body == before
  end

  test "a dismissed rule isn't proposed again for 90 days, then is",
       %{user: user, board: board} do
    age_page(set_rules(board, user), 200)

    s = by_rule(run(board), "ARCH-1")
    assert {:ok, _} = Gardener.dismiss(s, user, actor: Actor.web(user))

    refute by_rule(run(board), "ARCH-1")
    refute by_rule(run(board, now: DateTime.add(DateTime.utc_now(), 89 * 86_400)), "ARCH-1")

    again = by_rule(run(board, now: DateTime.add(DateTime.utc_now(), 91 * 86_400)), "ARCH-1")
    assert again
    assert again.id != s.id
  end

  test "a rule cited after it was proposed has its suggestion expire",
       %{user: user, board: board, todo: todo} do
    age_page(set_rules(board, user), 200)
    s = by_rule(run(board), "ARCH-1")

    card = card_fixture(todo, %{"title" => "Work"})
    comment!(card, "**Rejected** by checker.\n\nwhy\n\nChecks:\n\n- ARCH-1: broken", ago(1))

    refute by_rule(run(board), "ARCH-1")
    assert Repo.get!(Suggestion, s.id).state == "expired"
  end

  test "on by default at 90 days, and the window follows the setting", %{user: user, board: board} do
    assert Settings.for(board, IdleRule) == %{"enabled" => true, "days" => 90}
    age_page(set_rules(board, user), 50)
    assert find(IdleRule, board) == []
    assert Enum.member?(ids(find(IdleRule, board, settings: %{"days" => 30})), "ARCH-1")
  end

  test "rule_ids/1 reads ids, not codes inside longer words" do
    assert IdleRule.rule_ids("kept ux-4 and ARCH-12, not #4956 or PRE-ARCH-1x") ==
             ["UX-4", "ARCH-12"]
  end

  test "take_rule/2 takes the item and its continuation lines" do
    text =
      "## Rules\n\n- **A-1** should · judgement · One\n  more.\n- **A-2** should · judgement · Two.\n"

    assert {:ok, kept, item} = IdleRule.take_rule(text, "A-1")
    assert item == "- **A-1** should · judgement · One\n  more."
    assert kept == "## Rules\n\n- **A-2** should · judgement · Two.\n"
    assert IdleRule.take_rule(text, "A-3") == :error
  end
end

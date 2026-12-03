defmodule Slipdock.Gardener.MemoryFactTest do
  @moduledoc """
  Memory facts (#4377, W-3274 part 4): one line for a wiki page, filed as a
  gardener suggestion of the check `memory_fact`. Applying an add appends
  the line, a supersede rewrites the named line noting what it was, each as
  a revision; a supersede whose line has gone is refused with nothing
  written; a dismissal sticks; undo reverts the write; and only somebody
  who can write the page files one, and only a person applies it.
  """
  use Slipdock.DataCase, async: true

  import Slipdock.Fixtures

  alias Slipdock.{Access, Actor, Gardener, Repo, Wiki}
  alias Slipdock.Gardener.{Steps, Suggestion}
  alias Slipdock.Wiki.Page

  @body """
  # Slipdock

  - [decision] Runners pull jobs. (2026-11-01) [[capture a1]] (W-1)
  - [fact] The daemon is written in Go. (2026-11-02)
  """

  @old "- [decision] Runners pull jobs. (2026-11-01) [[capture a1]] (W-1)"
  @new "- [decision] Runners pull jobs over a websocket. (2026-12-03) [[capture b2]] (W-2)"

  setup do
    user = user_fixture()
    board = board_fixture(%{"name" => "Knowledge"}, owner: user)
    page = page_fixture(board, %{"title" => "Slipdock memory", "body" => @body}, user: user)
    source = page_fixture(board, %{"title" => "2026-12-03 14.10 code slipdock b2"}, user: user)
    %{user: user, board: board, page: page, source: source, web: Actor.web(user)}
  end

  defp file(ctx, attrs, user \\ nil) do
    Gardener.propose_fact(
      Repo.get!(Page, ctx.page.id),
      user || ctx.user,
      Map.merge(%{"source" => ctx.source.code}, attrs)
    )
  end

  defp body(ctx), do: Repo.get!(Page, ctx.page.id).body
  defp today, do: Date.to_iso8601(Date.utc_today())

  describe "filing" do
    test "an add holds the line, the target page, the change and the source", ctx do
      assert {:ok, s, :new} = file(ctx, %{"line" => "- [fact] Tests use example.com."})

      assert s.check == "memory_fact"
      assert s.board_id == ctx.board.id
      assert s.state == "open"

      assert s.proposal == [
               %{
                 "op" => "add_line",
                 "page" => ctx.page.id,
                 "line" => "- [fact] Tests use example.com."
               }
             ]

      assert s.subject == %{"cards" => [], "pages" => [ctx.page.id], "source" => ctx.source.id}
      assert s.explanation == "Add to “Slipdock memory”: - [fact] Tests use example.com."
      assert Gardener.person_only?(s)
      assert Gardener.label("memory_fact") == "Memory facts"
      assert "memory_fact" in Gardener.suggestion_keys()
    end

    test "supersedes makes it a supersede; an explanation given is kept", ctx do
      assert {:ok, s, :new} =
               file(ctx, %{"line" => @new, "supersedes" => @old, "explanation" => "Changed mind"})

      assert [%{"op" => "supersede_line", "line" => @new, "old" => @old}] = s.proposal
      assert s.explanation == "Changed mind"
    end

    test "the same line, page and change again is the one filed, whatever the source", ctx do
      {:ok, s, :new} = file(ctx, %{"line" => "- [fact] One."})
      other = page_fixture(ctx.board, %{"title" => "Another capture"}, user: ctx.user)

      assert {:ok, ^s, :exists} =
               Gardener.propose_fact(ctx.page, ctx.user, %{
                 "line" => "  - [fact] One.  ",
                 "source" => other.code
               })
    end

    test "what can't be filed is refused with why, and nothing is filed", ctx do
      for {attrs, words} <- [
            {%{"line" => ""}, "line is required"},
            {%{"line" => nil}, "line is required"},
            {%{"line" => "two\nlines"}, "line is one line"},
            {%{"line" => String.duplicate("x", 2001)}, "at most 2000"},
            {%{"line" => "x", "change" => "delete"}, "change is add or supersede"},
            {%{"line" => "x", "change" => "supersede"}, "supersedes is required"},
            {%{"line" => "x", "change" => "add", "supersedes" => @old}, "an add names no line"},
            {%{"line" => @old, "supersedes" => @old}, "nothing would change"},
            {%{"line" => @old}, "already has that line"},
            {%{"line" => "x", "supersedes" => "- [decision] Not there."},
             "no longer has the line this supersedes"},
            {%{"line" => "x", "source" => "W-999999999"}, "source: no page"},
            {%{"line" => "x", "source" => nil}, "source is required"}
          ] do
        assert {:error, message} = file(ctx, attrs), inspect(attrs)
        assert message =~ words, "#{inspect(attrs)}: #{message}"
      end

      assert Repo.aggregate(Suggestion, :count) == 0
    end

    test "a line that is on the page twice can't be superseded: it can't tell which", ctx do
      {:ok, page} = Wiki.update_page(ctx.page, %{"body" => @body <> @old <> "\n"}, user: ctx.user)

      assert {:error, message} =
               file(%{ctx | page: page}, %{"line" => @new, "supersedes" => @old})

      assert message =~ "2 times"
    end

    test "an archived or encrypted page takes none", ctx do
      {:ok, archived} = Wiki.archive_page(ctx.page)
      assert {:error, message} = file(%{ctx | page: archived}, %{"line" => "x"})
      assert message =~ "is archived"

      encrypted = %{Repo.get!(Page, ctx.page.id) | archived_at: nil, encrypted: true}
      assert {:error, "“Slipdock memory” is encrypted"} = Steps.plain(encrypted)
    end
  end

  describe "who may file" do
    test "somebody who can't write the page's board can't, even reading it", ctx do
      reader = user_fixture("fact-reader@example.com")
      {:ok, _} = Access.grant(ctx.board, reader, "read", ctx.user)
      stranger = user_fixture("fact-stranger@example.com")

      assert {:error, :forbidden} = file(ctx, %{"line" => "x"}, reader)
      assert {:error, :forbidden} = file(ctx, %{"line" => "x"}, stranger)
      assert Repo.aggregate(Suggestion, :count) == 0
    end

    test "a source the filer can't read is not there", ctx do
      owner = user_fixture("fact-elsewhere@example.com")
      elsewhere = board_fixture(%{"name" => "Private"}, owner: owner)
      hidden = page_fixture(elsewhere, %{"title" => "Secret capture"}, user: owner)

      assert {:error, message} = file(ctx, %{"line" => "x", "source" => hidden.code})
      assert message =~ "source: no page"
    end
  end

  describe "applying" do
    test "an add appends the line as a revision of its own, and undo takes it out", ctx do
      {:ok, s, :new} = file(ctx, %{"line" => "- [fact] Tests use example.com."})
      revisions = length(Wiki.list_revisions(ctx.page))

      assert {:ok, applied} = Gardener.apply(s, ctx.user, actor: ctx.web)
      assert applied.state == "applied"
      assert body(ctx) == @body <> "- [fact] Tests use example.com.\n"

      [revision | _] = Wiki.list_revisions(ctx.page)
      assert length(Wiki.list_revisions(ctx.page)) == revisions + 1
      assert {revision.via, revision.summary} == {"gardener", "memory fact: added a line"}
      assert revision.author_id == ctx.user.id

      assert {:ok, undone} = Gardener.undo(applied, ctx.user, actor: ctx.web)
      assert undone.state == "open"
      assert body(ctx) == @body
    end

    test "a supersede rewrites the named line, noting the old text and the date; undo puts it back",
         ctx do
      {:ok, s, :new} = file(ctx, %{"line" => @new, "supersedes" => @old})
      assert {:ok, applied} = Gardener.apply(s, ctx.user, actor: ctx.web)

      lines = String.split(body(ctx), "\n")

      assert (@new <>
                " (previously: [decision] Runners pull jobs. (2026-11-01) [[capture a1]] (W-1), " <>
                "#{today()})") in lines

      refute @old in lines
      # One line for the fact, not two contradicting ones.
      assert Enum.count(lines, &(&1 =~ "Runners pull jobs")) == 1
      assert "- [fact] The daemon is written in Go. (2026-11-02)" in lines

      [revision | _] = Wiki.list_revisions(ctx.page)
      assert revision.summary == "memory fact: superseded a line"

      assert {:ok, _} = Gardener.undo(applied, ctx.user, actor: ctx.web)
      assert body(ctx) == @body
    end

    test "a supersede keeps the old line's indent", ctx do
      {:ok, page} =
        Wiki.update_page(ctx.page, %{"body" => "- Topic\n  - [fact] Old.\n"}, user: ctx.user)

      {:ok, s, :new} =
        file(%{ctx | page: page}, %{"line" => "- [fact] New.", "supersedes" => "- [fact] Old."})

      {:ok, _} = Gardener.apply(s, ctx.user, actor: ctx.web)
      assert body(ctx) == "- Topic\n  - [fact] New. (previously: [fact] Old., #{today()})\n"
    end

    test "a supersede whose line has gone since is refused with why, and nothing is written",
         ctx do
      {:ok, s, :new} = file(ctx, %{"line" => @new, "supersedes" => @old})
      edited = String.replace(@body, @old, "- [decision] Somebody rewrote this.")
      {:ok, _} = Wiki.update_page(ctx.page, %{"body" => edited}, user: ctx.user)

      assert {:error, message} = Gardener.apply(s, ctx.user, actor: ctx.web)
      assert message =~ "“Slipdock memory” no longer has the line this supersedes"
      assert message =~ "nothing was written"
      assert body(ctx) == edited
      assert Gardener.get_suggestion(s.id).state == "open"
    end

    test "an add whose line has been written since is refused, not written twice", ctx do
      {:ok, s, :new} = file(ctx, %{"line" => "- [fact] Twice?"})

      {:ok, _} =
        Wiki.update_page(ctx.page, %{"body" => @body <> "- [fact] Twice?\n"}, user: ctx.user)

      assert {:error, message} = Gardener.apply(s, ctx.user, actor: ctx.web)
      assert message =~ "already has that line"
      assert Enum.count(String.split(body(ctx), "\n"), &(&1 == "- [fact] Twice?")) == 1
    end

    test "undo after the page was edited elsewhere reverts only the line", ctx do
      {:ok, s, :new} = file(ctx, %{"line" => @new, "supersedes" => @old})
      {:ok, applied} = Gardener.apply(s, ctx.user, actor: ctx.web)

      {:ok, _} =
        Wiki.update_page(ctx.page, %{"body" => body(ctx) <> "- [fact] Later.\n"}, user: ctx.user)

      assert {:ok, _} = Gardener.undo(applied, ctx.user, actor: ctx.web)
      assert body(ctx) == @body <> "- [fact] Later.\n"
    end

    test "undo once the written line itself has changed is refused, and nothing changes", ctx do
      {:ok, s, :new} = file(ctx, %{"line" => "- [fact] Added."})
      {:ok, applied} = Gardener.apply(s, ctx.user, actor: ctx.web)
      changed = String.replace(body(ctx), "- [fact] Added.", "- [fact] Added, then edited.")
      {:ok, _} = Wiki.update_page(ctx.page, %{"body" => changed}, user: ctx.user)

      assert {:error, message} = Gardener.undo(applied, ctx.user, actor: ctx.web)
      assert message =~ "has been changed or removed since"
      assert body(ctx) == changed
      assert Gardener.get_suggestion(s.id).state == "applied"
    end
  end

  describe "deciding" do
    test "only a person on the Tidy-up page decides one: any API caller is refused", ctx do
      {:ok, s, :new} = file(ctx, %{"line" => "- [fact] Gate."})

      for actor <- [Actor.runner(nil, 7, "loop"), Actor.mcp(%{user: ctx.user}), nil] do
        assert {:error, message} = Gardener.apply(s, ctx.user, actor: actor)
        assert message =~ "only a person can apply a proposed memory fact"
        assert {:error, _} = Gardener.dismiss(s, ctx.user, actor: actor)
      end

      assert body(ctx) == @body
      assert Gardener.get_suggestion(s.id).state == "open"
    end

    test "somebody who can only read the board can't apply it", ctx do
      {:ok, s, :new} = file(ctx, %{"line" => "- [fact] Gate."})
      reader = user_fixture("fact-reader2@example.com")
      {:ok, _} = Access.grant(ctx.board, reader, "read", ctx.user)

      assert {:error, :forbidden} = Gardener.apply(s, reader, actor: Actor.web(reader))
      assert body(ctx) == @body
    end

    test "a dismissal sticks: filing it again, or a run, brings nothing back", ctx do
      {:ok, s, :new} = file(ctx, %{"line" => @new, "supersedes" => @old})
      {:ok, dismissed} = Gardener.dismiss(s, ctx.user, actor: ctx.web)
      assert dismissed.state == "dismissed"

      assert {:ok, again, :exists} = file(ctx, %{"line" => @new, "supersedes" => @old})
      assert again.id == s.id
      assert again.state == "dismissed"

      {:ok, _} = Gardener.run(ctx.board)
      assert Gardener.list_open(ctx.board, check: "memory_fact") == []
      assert Gardener.get_suggestion(s.id).state == "dismissed"
      assert body(ctx) == @body
    end

    test "a run leaves an open one open", ctx do
      {:ok, s, :new} = file(ctx, %{"line" => "- [fact] Stays."})
      {:ok, _} = Gardener.run(ctx.board)
      assert Gardener.get_suggestion(s.id).state == "open"
    end
  end
end

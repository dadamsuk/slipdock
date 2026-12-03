defmodule Slipdock.Wiki.ConversationsTest do
  @moduledoc """
  A capture page (#4376): one per session in `Conversations/YYYY-MM/` of the
  Knowledge Base, named in the person's timezone, its front matter saying
  what it is. The same session again is a new revision of the same page,
  with `extraction: pending` again.
  """
  use Slipdock.DataCase, async: true

  import Slipdock.Fixtures

  alias Slipdock.{Accounts, Repo, Wiki}
  alias Slipdock.Wiki.{Conversations, Folders, FrontMatter, KnowledgeBase, Page}

  @fixtures Path.expand("../../support/fixtures/conversations", __DIR__)
  @session "5f0c2a7e-91d4-4c3b-8a21-7d6e5b4c3a21"

  setup do
    user = user_fixture()
    {:ok, kb} = KnowledgeBase.ensure(user)
    %{user: user, kb: kb}
  end

  defp fixture(name), do: File.read!(Path.join(@fixtures, name))

  defp capture(ctx, attrs, opts \\ []) do
    attrs = Map.merge(%{"source" => "code", "session_id" => @session}, attrs)
    Conversations.capture(ctx.user, ctx.kb, attrs, opts)
  end

  defp front(page), do: FrontMatter.yaml(Repo.get!(Page, page.id).front_matter)
  defp prop(page, key), do: FrontMatter.get(front(page), key)

  defp folder_path(page),
    do: page.folder_id |> then(&Repo.get!(Wiki.Folder, &1)) |> Folders.path()

  describe "a Claude Code session" do
    test "becomes a trimmed page in Conversations/YYYY-MM, named from its first time", ctx do
      assert {:ok, %{page: page, status: :created, cut: 0}} =
               capture(ctx, %{
                 "transcript" => fixture("claude_code.jsonl"),
                 "project" => "slipdock"
               })

      assert page.title == "2026-12-03 14.10 code slipdock 5f0c2a7e"
      assert page.board_id == ctx.kb.id
      assert folder_path(page) == "Conversations/2026-12"

      assert page.body =~ "**User:** Please make the retry limit three"
      assert page.body =~ "→ Bash(command: mix test test/retry_test.exs"
      refute page.body =~ "TOOL OUTPUT"
      refute page.body =~ "PRIVATE THINKING"

      assert front(page) ==
               """
               source: code
               session_id: 5f0c2a7e-91d4-4c3b-8a21-7d6e5b4c3a21
               project: slipdock
               started: 2026-12-03T14:10:01Z
               ended: 2026-12-03T14:12:30Z
               extraction: pending\
               """
    end

    test "is named in the person's own timezone", ctx do
      {:ok, user} = Accounts.update_profile(ctx.user, %{timezone: "Asia/Tokyo"})

      {:ok, %{page: page}} =
        capture(%{ctx | user: user}, %{"transcript" => fixture("claude_code.jsonl")})

      # 14.10 UTC is 23.10 in Tokyo; the front matter's times stay UTC.
      assert page.title == "2026-12-03 23.10 code chat 5f0c2a7e"
      assert prop(page, "started") == "2026-12-03T14:10:01Z"
    end

    test "times sent beat the file's own", ctx do
      {:ok, %{page: page}} =
        capture(ctx, %{
          "transcript" => fixture("claude_code.jsonl"),
          "started" => "2026-11-30T23:58:00+00:00",
          "ended" => "2026-12-01T00:30:00Z"
        })

      assert page.title =~ ~r/^2026-11-30 23\.58 /
      assert folder_path(page) == "Conversations/2026-11"
      assert prop(page, "started") == "2026-11-30T23:58:00Z"
      assert prop(page, "ended") == "2026-12-01T00:30:00Z"
    end
  end

  describe "a chat as plain text" do
    test "becomes a page, named from the time sent, or now", ctx do
      {:ok, %{page: page, status: :created}} =
        capture(
          ctx,
          %{"transcript" => fixture("chat.txt"), "source" => "chat", "session_id" => "chat-91ab"},
          at: ~U[2026-12-02 09:05:00Z]
        )

      assert page.title == "2026-12-02 09.05 chat chat chat91ab"
      assert folder_path(page) == "Conversations/2026-12"
      assert page.body =~ "Human: Tomatoes did well last year."
      assert prop(page, "source") == "chat"
      assert prop(page, "started") == nil
      assert prop(page, "extraction") == "pending"
    end
  end

  describe "the same session again" do
    test "replaces the text as a second revision of the one page, extraction pending again",
         ctx do
      first = fixture("claude_code.jsonl") |> String.split("\n") |> Enum.take(8)

      {:ok, %{page: page, status: :created}} =
        capture(ctx, %{"transcript" => Enum.join(first, "\n")})

      refute page.body =~ "Keep it at three"

      # Whatever read it since marked it done, and noted something of its own.
      yaml = front(page) |> FrontMatter.put("extraction", "done") |> FrontMatter.put("facts", "2")
      {:ok, _} = Wiki.update_page(page, %{"front_matter" => FrontMatter.with_yaml(nil, yaml)})

      {:ok, %{page: again, status: :updated}} =
        capture(ctx, %{"transcript" => fixture("claude_code.jsonl")})

      assert again.id == page.id
      assert again.title == page.title
      assert again.body =~ "Keep it at three from now on."
      assert prop(page, "extraction") == "pending"
      assert prop(page, "facts") == "2"

      assert [page.id] ==
               ctx.kb |> Wiki.list_pages() |> Enum.reject(&is_nil(&1.front_matter)) |> ids()

      # Created, marked done, captured again: the capture is a revision of
      # its own, never folded into the one before.
      [newest | _] = revisions = Wiki.list_revisions(again)
      assert length(revisions) == 3
      assert newest.body == again.body
      assert newest.summary == "Conversation captured again"
    end

    test "each capture is a revision of its own, however soon after the last", ctx do
      {:ok, %{page: page}} = capture(ctx, %{"transcript" => "before the compaction"})
      {:ok, %{status: :updated}} = capture(ctx, %{"transcript" => "at the end"})
      {:ok, %{status: :updated}} = capture(ctx, %{"transcript" => "resumed and ended again"})

      assert page |> Wiki.list_revisions() |> Enum.map(& &1.body) ==
               ["resumed and ended again", "at the end", "before the compaction"]
    end

    test "with the same text changes nothing", ctx do
      attrs = %{"transcript" => fixture("claude_code.jsonl")}
      {:ok, %{page: page}} = capture(ctx, attrs)

      assert {:ok, %{page: same, status: :unchanged}} = capture(ctx, attrs)
      assert same.id == page.id
      assert length(Wiki.list_revisions(page)) == 1
    end

    test "another session is another page", ctx do
      {:ok, %{page: one}} = capture(ctx, %{"transcript" => "one"})
      {:ok, %{page: two}} = capture(ctx, %{"transcript" => "two", "session_id" => "other-1"})
      assert one.id != two.id
    end

    test "is found by the key, not a page that only mentions the id", ctx do
      # An id that is a prefix of another's, and one in another key.
      {:ok, _} =
        Wiki.create_page(ctx.kb, %{
          "title" => "Mentions it",
          "body" => "x",
          "front_matter" => "---\nnote: session_id: #{@session}\n---\n\n"
        })

      {:ok, %{page: longer}} =
        capture(ctx, %{"transcript" => "a", "session_id" => @session <> "0"})

      {:ok, %{page: page, status: :created}} = capture(ctx, %{"transcript" => "b"})
      assert page.id != longer.id
    end

    test "a session on somebody else's Knowledge Base is theirs", ctx do
      other = user_fixture("other@example.com")
      {:ok, other_kb} = KnowledgeBase.ensure(other)

      {:ok, %{page: theirs}} =
        Conversations.capture(other, other_kb, %{
          "transcript" => "theirs",
          "source" => "chat",
          "session_id" => @session
        })

      {:ok, %{page: mine, status: :created}} = capture(ctx, %{"transcript" => "mine"})
      assert mine.id != theirs.id
      assert Repo.get!(Page, theirs.id).body == "theirs"
    end
  end

  describe "refused" do
    test "a bad source, session id or time, and a transcript with nothing to keep", ctx do
      for {attrs, said} <- [
            {%{"source" => "voice"}, "source must be code or chat"},
            {%{"session_id" => nil}, "session_id is required"},
            {%{"session_id" => "../../etc"}, "session_id must be"},
            {%{"session_id" => String.duplicate("a", 129)}, "session_id must be"},
            {%{"started" => "yesterday"}, "started must be a time in ISO 8601"},
            {%{"ended" => "2026-13-01"}, "ended must be a time in ISO 8601"},
            {%{"transcript" => "  \n\n "}, "nothing left to keep"}
          ] do
        attrs = Map.merge(%{"transcript" => "hello"}, attrs)
        assert {:error, :unprocessable_entity, message} = capture(ctx, attrs)
        assert message =~ said
      end

      assert Wiki.list_pages(ctx.kb) == []
    end
  end

  defp ids(pages), do: Enum.map(pages, & &1.id)
end

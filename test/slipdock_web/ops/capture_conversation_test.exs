defmodule SlipdockWeb.Ops.CaptureConversationTest do
  @moduledoc """
  `capture_conversation` defined once (#4376): REST's `POST
  /api/conversations` and the MCP tool capture alike and answer
  `{capture}`. It needs write on the Knowledge Base and nothing more: a
  token limited to it captures, a read-only token and one limited to
  another board are refused, and nothing is written.
  """
  use SlipdockWeb.ConnCase, async: true

  import Slipdock.Fixtures

  alias Slipdock.{Accounts, Wiki}
  alias Slipdock.Wiki.{FrontMatter, KnowledgeBase}

  @fixtures Path.expand("../../support/fixtures/conversations", __DIR__)
  @session "5f0c2a7e-91d4-4c3b-8a21-7d6e5b4c3a21"

  defp fixture(name), do: File.read!(Path.join(@fixtures, name))

  defp token_conn(user, opts) do
    {token, _} = Accounts.create_api_token(user, "capture hook", opts)

    build_conn()
    |> put_req_header("accept", "application/json")
    |> put_req_header("authorization", "Bearer " <> token)
  end

  defp kb_pages(user) do
    case KnowledgeBase.get(user) do
      nil -> []
      kb -> Wiki.list_pages(kb)
    end
  end

  defp args(extra \\ %{}) do
    Map.merge(
      %{transcript: fixture("claude_code.jsonl"), source: "code", session_id: @session},
      extra
    )
  end

  test "the MCP tool is the definition" do
    tool = SlipdockWeb.MCP.Tools.CaptureConversation
    assert tool.__op__() == SlipdockWeb.Ops.CaptureConversation
    assert tool.name() == "capture_conversation"
    assert tool.input_schema().required == ["transcript", "source", "session_id"]
    refute tool.read_only?()
  end

  test "REST makes the page (201), and again updates it (200), as MCP does", ctx do
    created =
      ctx.conn
      |> post("/api/conversations", args(%{project: "slipdock"}))
      |> json_response(201)

    assert %{
             "capture" => %{
               "status" => "created",
               "title" => "2026-12-03 14.10 code slipdock 5f0c2a7e",
               "code" => code,
               "cut" => 0
             }
           } = created

    {false, again} = call_mcp_tool(ctx.conn, "capture_conversation", args(%{transcript: "later"}))
    assert %{"capture" => %{"status" => "updated", "code" => ^code}} = again

    assert [page] = kb_pages(ctx.user)
    assert page.body == "later"
    assert FrontMatter.get(FrontMatter.yaml(page.front_matter), "extraction") == "pending"

    # The way each came in is on its revision.
    assert page |> Wiki.list_revisions() |> Enum.map(& &1.via) == ["mcp", "api"]
  end

  test "a missing or bad param is refused alike, and nothing saved", ctx do
    for {extra, said} <- [
          {%{source: "voice"}, "source must be code or chat"},
          {%{session_id: " "}, "session_id is required"},
          {%{transcript: ""}, "transcript is required"}
        ] do
      %{"error" => rest} =
        ctx.conn |> post("/api/conversations", args(extra)) |> json_response(400)

      assert rest == said
      assert {true, ^rest} = call_mcp_tool(ctx.conn, "capture_conversation", args(extra))
    end

    assert %{"error" => "started must be" <> _} =
             ctx.conn
             |> post("/api/conversations", args(%{started: "soon"}))
             |> json_response(422)

    assert kb_pages(ctx.user) == []
  end

  test "a transcript over the JSON parser's usual 8 MB is taken", ctx do
    # A coding session's file is mostly tool output, and is sent whole.
    output = %{
      "type" => "user",
      "message" => %{
        "content" => [%{"type" => "tool_result", "content" => String.duplicate("o", 9_000_000)}]
      }
    }

    said = %{"type" => "user", "message" => %{"content" => "Keep this."}}
    transcript = Enum.map_join([said, output], "\n", &Jason.encode!/1)

    assert %{"capture" => %{"status" => "created", "chars" => chars}} =
             ctx.conn
             |> put_req_header("content-type", "application/json")
             |> post("/api/conversations", Jason.encode!(args(%{transcript: transcript})))
             |> json_response(201)

    assert chars == String.length("**User:** Keep this.")
  end

  describe "who may capture" do
    test "a token limited to the Knowledge Base can, by REST and MCP", %{user: user} do
      {:ok, kb} = KnowledgeBase.ensure(user)
      conn = token_conn(user, scope: "write", scope_boards: [kb.id])

      assert %{"capture" => %{"status" => "created"}} =
               conn |> post("/api/conversations", args()) |> json_response(201)

      assert {false, %{"capture" => %{"status" => "updated"}}} =
               call_mcp_tool(conn, "capture_conversation", args(%{transcript: "again"}))

      assert [%{body: "again"} = page] = kb_pages(user)
      # The token's name is on the revision: which machine sent it.
      assert hd(Wiki.list_revisions(page)).agent == "capture hook"
    end

    test "a read-only token, or one limited to another board, can't, and nothing is written",
         %{user: user} do
      other = board_fixture(%{"name" => "Elsewhere"}, owner: user)

      for conn <- [
            token_conn(user, scope: "read"),
            token_conn(user, scope: "write", scope_boards: [other.id])
          ] do
        assert %{"error" => error} =
                 conn |> post("/api/conversations", args()) |> json_response(403)

        assert error =~ "API token"
        assert {true, _refused} = call_mcp_tool(conn, "capture_conversation", args())
      end

      assert kb_pages(user) == []
    end

    test "a token limited to another board is told it is the token's scope, on both doors",
         %{user: user} do
      other = board_fixture(%{"name" => "Elsewhere"}, owner: user)
      conn = token_conn(user, scope: "write", scope_boards: [other.id])

      said =
        "this API token's scope doesn't allow it to edit this board (see Account → API tokens)"

      assert %{"error" => "forbidden: " <> ^said} =
               conn |> post("/api/conversations", args()) |> json_response(403)

      assert {true, refused} = call_mcp_tool(conn, "capture_conversation", args())
      assert refused =~ said
      assert kb_pages(user) == []
    end
  end
end

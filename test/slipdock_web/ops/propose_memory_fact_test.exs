defmodule SlipdockWeb.Ops.ProposeMemoryFactTest do
  @moduledoc """
  `propose_memory_fact` defined once (#4377): REST's `POST
  /api/pages/:id/memory_facts` and the MCP tool file a memory fact alike
  (line, target page, change, source), answer the same, refuse the same
  calls in the same words, and refuse somebody who can't write the page.
  Deciding one stays the Tidy-up page's: `garden_decide` is refused.
  """
  use SlipdockWeb.ConnCase, async: true

  import Slipdock.Fixtures

  alias Slipdock.{Access, Gardener, Repo}
  alias Slipdock.Gardener.Suggestion
  alias Slipdock.Wiki.Page

  @body "# People\n\n- [fact] Sam runs the printers. (2026-11-01)\n"

  setup %{user: user} do
    board = board_fixture(%{"name" => "Knowledge", "code" => "kb4377"}, owner: user)
    page = page_fixture(board, %{"title" => "People", "body" => @body}, user: user)
    source = page_fixture(board, %{"title" => "2026-12-03 capture c3"}, user: user)
    %{board: board, page: page, source: source}
  end

  defp rest(conn, page, args, status),
    do: conn |> post("/api/pages/#{page}/memory_facts", args) |> json_response(status)

  test "the MCP tool is the definition" do
    tool = SlipdockWeb.MCP.Tools.ProposeMemoryFact
    assert tool.__op__() == SlipdockWeb.Ops.ProposeMemoryFact
    assert tool.name() == "propose_memory_fact"
    assert tool.input_schema().required == ["page", "line", "source"]
    refute tool.read_only?()
  end

  test "REST files an add: 201 with the suggestion, its source named; again, 200 with it", ctx do
    args = %{line: "- [fact] Tests use example.com.", source: ctx.source.code}
    r = rest(ctx.conn, ctx.page.code, args, 201)

    assert r["created"] == true
    s = r["suggestion"]
    assert s["check"] == "memory_fact"
    assert s["label"] == "Memory facts"
    assert s["state"] == "open"
    assert s["person_only"] == true
    assert s["source"]["id"] == ctx.source.id
    assert s["source"]["code"] == ctx.source.code

    assert [
             %{
               "op" => "add_line",
               "page" => page_id,
               "page_code" => code,
               "line" => "- [fact] Tests use example.com."
             }
           ] = s["proposal"]

    assert {page_id, code} == {ctx.page.id, ctx.page.code}

    again = rest(ctx.conn, ctx.page.code, args, 200)
    assert {again["created"], again["suggestion"]["id"]} == {false, s["id"]}
  end

  test "MCP files a supersede, and it answers as REST does", ctx do
    {false, r} =
      call_mcp_tool(ctx.conn, "propose_memory_fact", %{
        page: "People",
        board: "kb4377",
        line: "- [fact] Sam runs the printers and the scanners. (2026-12-03)",
        supersedes: "- [fact] Sam runs the printers. (2026-11-01)",
        source: ctx.source.code
      })

    assert r["created"] == true

    assert [%{"op" => "supersede_line", "old" => "- [fact] Sam runs the printers. (2026-11-01)"}] =
             r["suggestion"]["proposal"]

    rest = rest(ctx.conn, ctx.page.code, %{line: "x", source: ctx.source.code}, 201)
    assert Map.keys(r) == Map.keys(rest)
    assert Map.keys(r["suggestion"]) == Map.keys(rest["suggestion"])
  end

  test "the same refusals in the same words, and nothing is filed", ctx do
    for {args, status} <- [
          {%{source: ctx.source.code}, 400},
          {%{line: "x"}, 400},
          {%{line: "x", source: ctx.source.code, change: "delete"}, 400},
          {%{line: "x", source: ctx.source.code, change: "supersede"}, 422},
          {%{line: "x", source: ctx.source.code, supersedes: "- not on the page"}, 422},
          {%{line: "- [fact] Sam runs the printers. (2026-11-01)", source: ctx.source.code}, 422}
        ] do
      %{"error" => error} = rest(ctx.conn, ctx.page.code, args, status)

      assert {true, ^error} =
               call_mcp_tool(ctx.conn, "propose_memory_fact", Map.put(args, :page, ctx.page.code))
    end

    assert %{"error" => "unknown field(s): steps"} =
             rest(ctx.conn, ctx.page.code, %{line: "x", source: ctx.source.code, steps: []}, 400)

    assert Repo.aggregate(Suggestion, :count) == 0
  end

  test "somebody who can only read the page's board is refused; a stranger finds no page", ctx do
    reader = user_fixture("kb-reader@example.com")
    {:ok, _} = Access.grant(ctx.board, reader, "read", ctx.user)
    stranger = user_fixture("kb-stranger@example.com")
    args = %{line: "x", source: ctx.source.code}

    rest(conn_as(reader), ctx.page.code, args, 403)

    assert {true, _} =
             call_mcp_tool(
               conn_as(reader),
               "propose_memory_fact",
               Map.put(args, :page, ctx.page.code)
             )

    rest(conn_as(stranger), ctx.page.code, args, 404)

    assert Repo.aggregate(Suggestion, :count) == 0
  end

  test "garden_decide can't apply one: it is decided on the Tidy-up page", ctx do
    %{"suggestion" => %{"id" => id}} =
      rest(ctx.conn, ctx.page.code, %{line: "- [fact] Gate.", source: ctx.source.code}, 201)

    %{"error" => error} =
      ctx.conn |> post("/api/garden/suggestions/#{id}/apply", %{}) |> json_response(422)

    assert error =~ "only a person can apply a proposed memory fact"
    assert error =~ "/boards/#{ctx.board.id}/tidy"

    {true, text} =
      call_mcp_tool(ctx.conn, "garden_decide", %{
        suggestion: id,
        decision: "apply",
        confirm: true
      })

    assert text =~ "only a person can apply a proposed memory fact"
    assert Repo.get!(Page, ctx.page.id).body == @body
    assert Gardener.get_suggestion(id).state == "open"
  end

  test "the board's garden listing shows it, with its source", ctx do
    rest(ctx.conn, ctx.page.code, %{line: "- [fact] Listed.", source: ctx.source.code}, 201)

    %{"suggestions" => [s]} =
      ctx.conn
      |> get("/api/boards/#{ctx.board.id}/garden?check=memory_fact")
      |> json_response(200)

    assert s["check"] == "memory_fact"
    assert s["source"]["title"] == "2026-12-03 capture c3"
  end
end

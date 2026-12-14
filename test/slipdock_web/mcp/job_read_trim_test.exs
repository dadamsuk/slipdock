defmodule SlipdockWeb.MCP.JobReadTrimTest do
  @moduledoc """
  What a runner job's reads leave out (#3177). Under a job for the card it
  reads, `get_card` drops `shipping.instructions`, which the job's prompt
  already carries, unless `include` asks for them; the short guide gives
  the job's board in full and every other board a line. A read outside a
  job, or naming a job the reader's runner doesn't hold, is unchanged.
  """
  use SlipdockWeb.ConnCase, async: true

  import Slipdock.Fixtures

  alias Slipdock.{Accounts, Boards, Runners}
  alias Slipdock.Runners.Job

  setup %{user: user} do
    board = board_fixture(%{"name" => "Ships", "code" => unique_code()}, owner: user)

    {:ok, board} =
      Boards.update_board(board, %{"verify_work" => true, "ship_via" => "pull_request"})

    [_backlog, todo, _doing, _done] = board.columns
    card = card_fixture(todo, %{"title" => "Work"})
    other = board_fixture(%{"name" => "Elsewhere", "code" => unique_code()}, owner: user)
    {token, _} = Accounts.create_api_token(user, "bot")

    {:ok, runner, _} = Runners.create_runner(board, %{"name" => "Dev", "pool" => "dev"}, user)
    {:ok, _} = Runners.queue(card, %{pool: "dev", kind: "claude", prompt: "Go."})
    %Job{} = job = Runners.claim(runner)

    %{board: board, card: card, other: other, token: token, job: job, todo: todo}
  end

  defp agent(ctx, job \\ nil) do
    conn =
      build_conn()
      |> put_req_header("accept", "application/json")
      |> put_req_header("authorization", "Bearer " <> ctx.token)

    if job, do: put_req_header(conn, "x-slipdock-job", to_string(job.id)), else: conn
  end

  defp mcp(conn, tool, args) do
    result =
      conn
      |> put_req_header("content-type", "application/json")
      |> post(
        "/mcp",
        Jason.encode!(%{
          jsonrpc: "2.0",
          id: 1,
          method: "tools/call",
          params: %{name: tool, arguments: args}
        })
      )
      |> json_response(200)
      |> Map.fetch!("result")

    assert result["isError"] == false, inspect(result["content"])
    [%{"text" => text}] = result["content"]
    Jason.decode!(text)
  end

  describe "get_card's shipping" do
    test "under the card's own job, the instructions are left out", ctx do
      branch = "card-#{ctx.card.id}"
      shipping = mcp(agent(ctx, ctx.job), "get_card", %{card: ctx.card.id})["shipping"]

      assert %{"via" => "pull_request", "branch" => ^branch, "neutral" => false} = shipping
      refute Map.has_key?(shipping, "instructions")
    end

    test "include: [\"shipping\"] brings them back under the job", ctx do
      card = mcp(agent(ctx, ctx.job), "get_card", %{card: ctx.card.id, include: ["shipping"]})
      assert card["shipping"]["instructions"] =~ "never push the default branch"
    end

    test "a read outside a job keeps them", ctx do
      card = mcp(agent(ctx), "get_card", %{card: ctx.card.id})
      assert card["shipping"]["instructions"] =~ "never push the default branch"
    end

    test "a read of another card under the job keeps them", ctx do
      second = card_fixture(ctx.todo, %{"title" => "Another"})
      card = mcp(agent(ctx, ctx.job), "get_card", %{card: second.id})
      assert card["shipping"]["instructions"] =~ "never push the default branch"
    end

    test "a job that has finished no longer trims", ctx do
      ctx.job |> Ecto.Changeset.change(status: "done") |> Slipdock.Repo.update!()
      card = mcp(agent(ctx, ctx.job), "get_card", %{card: ctx.card.id})
      assert card["shipping"]["instructions"] =~ "never push the default branch"
    end
  end

  describe "the short guide's boards" do
    test "under a job, its board in full and the others a line each", ctx do
      guide = mcp(agent(ctx, ctx.job), "get_guide", %{})["guide"]
      [_, boards] = String.split(guide, "## Your boards right now", parts: 2)

      assert boards =~ "**##{ctx.board.id} Ships** (`#{ctx.board.code}`)"
      assert boards =~ "- lists: "

      assert boards =~
               "- ##{ctx.other.id} Elsewhere (`#{ctx.other.code}`): `get_board` for its lists"

      refute boards =~ "**##{ctx.other.id} Elsewhere**"
    end

    test "GET /api/guide?section=short does the same under a job", ctx do
      guide = agent(ctx, ctx.job) |> get(~p"/api/guide?section=short") |> response(200)
      assert guide =~ "**##{ctx.board.id} Ships**"
      assert guide =~ "- ##{ctx.other.id} Elsewhere (`#{ctx.other.code}`): `get_board`"
    end

    test "outside a job, every board in full as before", ctx do
      guide = mcp(agent(ctx), "get_guide", %{})["guide"]
      assert guide =~ "**##{ctx.board.id} Ships**"
      assert guide =~ "**##{ctx.other.id} Elsewhere**"
    end

    test "a job the reader's runner doesn't hold changes nothing", ctx do
      stranger = user_fixture("stranger-#{System.unique_integer([:positive])}@example.com")
      {token, _} = Accounts.create_api_token(stranger, "bot")
      _ = board_fixture(%{"name" => "Theirs", "code" => unique_code()}, owner: stranger)

      guide =
        build_conn()
        |> put_req_header("authorization", "Bearer " <> token)
        |> put_req_header("x-slipdock-job", to_string(ctx.job.id))
        |> get(~p"/api/guide?section=short")
        |> response(200)

      assert guide =~ "Theirs"
      refute guide =~ "##{ctx.board.id} Ships"
    end
  end
end

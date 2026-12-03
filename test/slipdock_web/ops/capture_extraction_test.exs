defmodule SlipdockWeb.Ops.CaptureExtractionTest do
  @moduledoc """
  A capture's extraction job over the doors (#4379): `capture_conversation`
  answers the `job` it queued in the Knowledge Base's `memory` pool, and
  `claim_job` on that pool hands it out with the page code as its prompt.
  Progress, the log, cancel and finish work on it as on any pool's job,
  though it has no card: they are asked of its board.
  """
  use SlipdockWeb.ConnCase, async: true

  import Slipdock.Fixtures

  alias Slipdock.{Accounts, Repo}
  alias Slipdock.Boards.Comment
  alias Slipdock.Runners.Job
  alias Slipdock.Wiki.KnowledgeBase

  @session "5f0c2a7e-91d4-4c3b-8a21-7d6e5b4c3a21"

  defp call(conn, name, args) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post(
      "/mcp",
      Jason.encode!(%{
        jsonrpc: "2.0",
        id: 1,
        method: "tools/call",
        params: %{name: name, arguments: args}
      })
    )
    |> json_response(200)
    |> Map.fetch!("result")
  end

  defp ok!(result) do
    assert result["isError"] == false, inspect(result["content"])
    [%{"text" => text}] = result["content"]
    mcp_data(result) || Jason.decode!(text)
  end

  defp error!(result) do
    assert result["isError"] == true
    [%{"text" => text}] = result["content"]
    text
  end

  defp capture!(conn, text, session \\ @session) do
    conn
    |> call("capture_conversation", %{transcript: text, source: "chat", session_id: session})
    |> ok!()
    |> Map.fetch!("capture")
  end

  defp kb(user) do
    {:ok, kb} = KnowledgeBase.ensure(user)
    kb
  end

  defp claim!(conn, user),
    do: conn |> call("claim_job", %{board: kb(user).code, pool: "memory"}) |> ok!()

  test "the capture answers its job, and claim_job hands it out with the page code", ctx do
    created = capture!(ctx.conn, "We chose three retries.")
    assert is_integer(created["job"])

    # The same text again: no job.
    assert %{"status" => "unchanged", "job" => nil} =
             capture!(ctx.conn, "We chose three retries.")

    # Changed before anyone took it: the same job.
    assert %{"status" => "updated", "job" => same} = capture!(ctx.conn, "We chose four.")
    assert same == created["job"]

    claimed = claim!(ctx.conn, ctx.user)

    assert %{"job" => id, "kind" => "memory", "card" => nil, "card_url" => nil, "prompt" => p} =
             claimed

    assert id == created["job"]
    assert p == created["code"]

    # Taken: the next change queues a new one.
    assert %{"job" => next} = capture!(ctx.conn, "We chose five.")
    assert next != id
  end

  test "REST answers the job too, and claims it on the memory pool", ctx do
    conn = conn_as(ctx.user)

    created =
      conn
      |> post("/api/conversations", %{
        transcript: "We chose blue.",
        source: "chat",
        session_id: @session
      })
      |> json_response(201)
      |> Map.fetch!("capture")

    claimed =
      conn
      |> post("/api/boards/#{kb(ctx.user).code}/jobs/claim", %{pool: "memory"})
      |> json_response(200)
      |> Map.fetch!("job")

    assert claimed["id"] == created["job"]
    assert claimed["prompt"] == created["code"]
    assert claimed["kind"] == "memory"
  end

  describe "a claimed memory job" do
    setup ctx do
      created = capture!(ctx.conn, "We chose three retries.")
      claim!(ctx.conn, ctx.user)
      %{job: created["job"], code: created["code"]}
    end

    test "takes progress and a note in its log, and finishes", ctx do
      assert %{"status" => "ok"} =
               ctx.conn
               |> call("job_progress", %{job: ctx.job, step: "reading the page", note: "3 facts"})
               |> ok!()

      job = Repo.get!(Job, ctx.job)
      assert job.status == "running"
      assert job.step == "reading the page"
      # No card: the note is a comment nowhere.
      assert Repo.aggregate(Comment, :count) == 0
      assert job.log_tail == "3 facts"

      log = ctx.conn |> get("/api/jobs/#{ctx.job}/log") |> json_response(200)
      assert log["job"]["id"] == ctx.job

      assert %{"status" => "done"} =
               ctx.conn
               |> call("finish_job", %{job: ctx.job, outcome: "done", summary: "1 written"})
               |> ok!()

      assert %Job{status: "done", output: "1 written"} = Repo.get!(Job, ctx.job)
    end

    test "is cancelled by REST, and progress then says cancel", ctx do
      body = ctx.conn |> post("/api/jobs/#{ctx.job}/cancel") |> json_response(200)
      assert body["job"]["id"] == ctx.job
      assert body["job"]["cancel_requested"]

      assert %{"status" => "cancel"} = ctx.conn |> call("job_progress", %{job: ctx.job}) |> ok!()

      assert %{"status" => "cancelled"} =
               ctx.conn |> call("finish_job", %{job: ctx.job, outcome: "done"}) |> ok!()
    end

    test "reports and finishes over REST as a session does", ctx do
      assert %{"status" => "ok"} =
               ctx.conn
               |> post("/api/jobs/#{ctx.job}/progress", %{step: "reading", note: "a note"})
               |> json_response(200)

      assert Repo.get!(Job, ctx.job).step == "reading"
      assert Repo.get!(Job, ctx.job).log_tail == "a note"
      assert Repo.aggregate(Comment, :count) == 0

      assert %{"job" => %{"status" => "done"}} =
               ctx.conn
               |> post("/api/jobs/#{ctx.job}/finish", %{outcome: "done", summary: "ok"})
               |> json_response(200)
    end

    test "can't park on a wait: it has no card", ctx do
      assert error!(
               call(ctx.conn, "finish_job", %{
                 job: ctx.job,
                 outcome: "waiting",
                 wait: %{needs: "Which page?"}
               })
             ) =~ "no card to wait on"

      assert ctx.conn
             |> post("/api/jobs/#{ctx.job}/finish", %{
               outcome: "waiting",
               wait: %{needs: "Which page?"}
             })
             |> json_response(422)
             |> Map.fetch!("error") =~ "no card to wait on"

      assert Repo.get!(Job, ctx.job).status == "claimed"
    end

    test "is nobody else's: another person can't read, report on or cancel it", ctx do
      outsider = conn_as(user_fixture("someone-else@example.com"))

      assert get(outsider, "/api/jobs/#{ctx.job}/log").status in [403, 404]
      assert post(outsider, "/api/jobs/#{ctx.job}/cancel").status in [403, 404]
      assert error!(call(outsider, "job_progress", %{job: ctx.job})) =~ ~r/./
      assert Repo.get!(Job, ctx.job).cancel_requested_at == nil
    end

    test "a token limited to another board can't report on it", ctx do
      other = board_fixture(%{"name" => "Elsewhere"}, owner: ctx.user)

      {token, _} =
        Accounts.create_api_token(ctx.user, "elsewhere", scope: "write", scope_boards: [other.id])

      conn =
        build_conn()
        |> put_req_header("accept", "application/json")
        |> put_req_header("authorization", "Bearer " <> token)

      assert post(conn, "/api/jobs/#{ctx.job}/cancel").status in [403, 404]
      assert Repo.get!(Job, ctx.job).cancel_requested_at == nil
    end
  end
end

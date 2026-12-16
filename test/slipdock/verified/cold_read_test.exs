defmodule Slipdock.Verified.ColdReadTest do
  @moduledoc """
  The cold read (#4952): a verify job that judges a change reads the diff
  alone first, writes two sentences on what it does, then grades them
  against the bar A to D, given as `cold_read=<grade>:<reading>` and kept in
  `verify_checks`. It only reports: no grade is a failing part, and a
  verdict without it is decided as before.
  """
  use SlipdockWeb.ConnCase, async: true

  import Slipdock.Fixtures

  alias Slipdock.{Accounts, Boards, Repo, Verified}
  alias Slipdock.Boards.Card
  alias Slipdock.Verified.Checks

  @reading "Adds a cold-read step to the verify prompt: it reads the diff first. For reviewers."

  describe "the check" do
    test "a line parses into the grade and the reading, colons and all" do
      assert {:ok, %{"cold_read" => %{"grade" => "B", "reading" => @reading}}} =
               Checks.parse(["cold_read=b:\"#{@reading}\""])

      assert {:ok, %{"cold_read" => %{"grade" => "C"}}} =
               Checks.parse(["cold-read=C:Something else."])
    end

    test "the map form parses too, as REST and MCP may send it" do
      assert {:ok, %{"cold_read" => %{"grade" => "A", "reading" => "Two sentences."}}} =
               Checks.parse(%{"cold_read" => %{"grade" => "a", "reading" => "Two sentences."}})
    end

    test "a grade outside A to D, or no reading, is refused with the shape" do
      for line <- [
            "cold_read=E:Two sentences.",
            "cold_read=B",
            "cold_read=B:  ",
            "cold_read=ok:x"
          ] do
        assert {:error, msg} = Checks.parse([line])
        assert msg =~ "cold_read=<A|B|C|D>:"
      end

      assert {:error, _} = Checks.parse(%{"cold_read" => %{"grade" => "B"}})
    end

    test "no grade is a failing part, so an acceptance can carry a D" do
      {:ok, checks} = Checks.parse(["cold_read=D:Describes something else.", "bar:1=ok"])

      assert Checks.failing(checks) == []
      assert Checks.blocking(checks) == []
      assert Checks.cold_read_grade(checks) == "D"
      assert Checks.cold_read_grade(%{"bar" => []}) == nil

      assert [{"cold read", "grade D", "Describes something else."}, {"bar 1", "ok", nil}] =
               Checks.lines(checks)

      refute Checks.failing_result?("grade D")
    end

    test "without its words, the grade stays and the reading goes" do
      {:ok, checks} = Checks.parse(["cold_read=B:#{@reading}"])
      assert Checks.without_notes(checks)["cold_read"] == %{"grade" => "B"}
    end
  end

  describe "the verify prompt" do
    setup %{user: user} do
      board = board_fixture(%{"name" => "Cold", "code" => unique_code()}, owner: user)
      doing = Enum.find(board.columns, &(&1.category == "doing"))

      card =
        card_fixture(doing, %{"title" => "Export header"})
        |> Ecto.Changeset.change(
          bar: "1. The export has a header row.",
          evidence_commit: "abc1234"
        )
        |> Repo.update!()

      %{board: board, card: card}
    end

    test "starts with the cold read, before the bar, with the A–D scale", ctx do
      prompt = Verified.verify_prompt(ctx.card, ctx.board)

      {cold, _} = :binary.match(prompt, "Before anything below: the cold read.")
      {bar, _} = :binary.match(prompt, "The bar (what done means)")
      assert cold < bar

      assert prompt =~ "Read the change's diff and nothing else"
      assert prompt =~ "abc1234"
      assert prompt =~ "Write two sentences: what the change does, and for whom."
      assert prompt =~ ~s(`slipdock job-progress --step "cold read: <the two sentences>"`)
      assert prompt =~ "- A: they say what the bar asks."
      assert prompt =~ "- B: they say most of it, with a part only inferable."
      assert prompt =~ "- C: a reader would miss a main part."
      assert prompt =~ "- D: they describe something else."
      assert prompt =~ "it is never a failing part"

      assert prompt =~
               ~s(accept --evidence-commit abc1234 --reason "what you checked, each check in turn" --check cold_read=B:)

      assert prompt =~ "`cold_read=<A|B|C|D>:<your two sentences>`"
    end

    test "is left out where there is no change to read, and from an audit", ctx do
      no_commit = ctx.card |> Ecto.Changeset.change(evidence_commit: nil) |> Repo.update!()
      refute Verified.verify_prompt(no_commit, ctx.board) =~ "the cold read"

      no_code =
        ctx.card |> Ecto.Changeset.change(evidence_no_code: "a sweep") |> Repo.update!()

      refute Verified.verify_prompt(no_code, ctx.board) =~ "the cold read"

      spike = ctx.card |> Ecto.Changeset.change(profile: "spike") |> Repo.update!()
      refute Verified.verify_prompt(spike, ctx.board) =~ "the cold read"
      refute Verified.audit_prompt(ctx.card, ctx.board) =~ "cold read"
    end
  end

  describe "a verdict" do
    setup %{user: user} do
      board = board_fixture(%{"name" => "Cold", "code" => unique_code()}, owner: user)
      {:ok, board} = Boards.update_board(board, %{"verify_work" => true})
      doing = Enum.find(board.columns, &(&1.category == "doing"))
      card = card_fixture(doing, %{"title" => "Export"})

      user
      |> agent("builder")
      |> patch(~p"/api/cards/#{card.id}", %{"completed" => true})
      |> json_response(200)

      %{board: board, card: card, checker: agent(user, "checker")}
    end

    defp agent(user, label) do
      {token, _} = Accounts.create_api_token(user, label)

      build_conn()
      |> put_req_header("accept", "application/json")
      |> put_req_header("authorization", "Bearer " <> token)
    end

    test "an acceptance keeps the cold read, a D included", ctx do
      ctx.checker
      |> post(~p"/api/cards/#{ctx.card.id}/verify", %{
        "decision" => "accept",
        "reason" => "Met",
        "checks" => ["cold_read=D:#{@reading}", "bar:1=ok"]
      })
      |> json_response(200)

      card = Repo.get!(Card, ctx.card.id)
      assert card.verify_state == "accepted"
      assert card.verify_checks["cold_read"] == %{"grade" => "D", "reading" => @reading}
    end

    test "a rejection can't stand on the grade alone", ctx do
      assert %{"error" => msg} =
               ctx.checker
               |> post(~p"/api/cards/#{ctx.card.id}/verify", %{
                 "decision" => "reject",
                 "reason" => "Reads as something else",
                 "checks" => ["cold_read=D:#{@reading}"]
               })
               |> json_response(422)

      assert msg =~ "a rejection names what fails"
      assert Repo.get!(Card, ctx.card.id).verify_state == "pending"
    end

    test "the card panel shows the grade and the reading", ctx do
      ctx.checker
      |> post(~p"/api/cards/#{ctx.card.id}/verify", %{
        "decision" => "accept",
        "reason" => "Met",
        "checks" => ["cold_read=C:#{@reading}", "bar:1=ok"]
      })
      |> json_response(200)

      page =
        ctx.conn
        |> get(~p"/boards/#{ctx.board}/cards/#{ctx.card}")
        |> html_response(200)
        |> LazyHTML.from_document()

      [first] = page |> LazyHTML.query("#card-verify-check-0") |> Enum.to_list()
      text = LazyHTML.text(first)
      assert text =~ "cold read"
      assert text =~ "grade C"
      assert text =~ "For reviewers."
      assert page |> LazyHTML.query("#card-verify-check-0 .hero-eye") |> Enum.count() == 1
      assert page |> LazyHTML.query("#card-verify-check-0 .text-error") |> Enum.count() == 0
    end
  end
end

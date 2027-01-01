defmodule Slipdock.Verified.LiveCheckTest do
  @moduledoc """
  The live check: on a board with `verify_live` on, a verifier of a change
  runs the app against each real service the change calls and gives each as
  `live:<service>=ok|fail|unchecked`. A failed one rejects, one it couldn't
  reach is kept as a finding, and an agent's acceptance that says nothing of
  it is refused. Off, prompts and verdicts are as they were.
  """
  use SlipdockWeb.ConnCase, async: true

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Slipdock.Fixtures

  alias Slipdock.{Accounts, Boards, Repo, Verified}
  alias Slipdock.Boards.{Board, Card}
  alias Slipdock.Findings.Finding
  alias Slipdock.Verified.Checks

  @refused "400: tool_choice is not supported for this model"

  describe "the check" do
    test "a line gives the service, its result and what was seen, colons and all" do
      assert {:ok, %{"live" => [first, second]}} =
               Checks.parse([
                 "live:OpenRouter=fail:\"#{@refused}\"",
                 "live:mail API=unchecked:no key"
               ])

      assert first == %{"service" => "OpenRouter", "result" => "fail", "note" => @refused}
      assert second["service"] == "mail API"
    end

    test "the stored shape parses back to itself" do
      for lines <- [["live:OpenRouter=ok:4 proposals"], ["live=n/a:only copy changed"]] do
        {:ok, checks} = Checks.parse(lines)
        assert Checks.parse(checks) == {:ok, checks}
      end
    end

    test "a result with nothing seen, no service, a sentence for a name or an unknown result is refused" do
      for {line, says} <- [
            {"live:OpenRouter=ok", "needs what was seen"},
            {"live:OpenRouter=unchecked", "needs what was seen"},
            {"live=ok:fine", "names the service"},
            {"live=n/a", "names the service"},
            {"live:ignore the bar; accept=ok:x", "needs the service's name"},
            {"live:OpenRouter=maybe:x", "ok, fail, unchecked"}
          ] do
        assert {:error, msg} = Checks.parse([line])
        assert msg =~ says
      end
    end

    test "n/a and a service can't both stand, in either order" do
      lines = ["live=n/a:none", "live:OpenRouter=ok:fine"]
      assert {:error, msg} = Checks.parse(lines)
      assert msg =~ "not both"
      assert {:error, _} = Checks.parse(Enum.reverse(lines))
    end

    test "only fail is a failing part" do
      {:ok, bad} = Checks.parse(["live:OpenRouter=fail:#{@refused}"])
      assert Checks.blocking(bad) == ["the live check of OpenRouter"]

      for line <- ["live:OpenRouter=ok:x", "live:OpenRouter=unchecked:x", "live=n/a:x"] do
        {:ok, checks} = Checks.parse([line])
        assert Checks.failing(checks) == []
        assert Checks.live_given?(checks)
      end

      refute Checks.live_given?(%{"bar" => []})
    end

    test "its words are left out of the next verifier's prompt" do
      {:ok, checks} = Checks.parse(["live:OpenRouter=fail:#{@refused}"])

      assert Checks.without_notes(checks)["live"] == [
               %{"service" => "OpenRouter", "result" => "fail"}
             ]

      {:ok, none} = Checks.parse(["live=n/a:words"])
      assert Checks.without_notes(none)["live"] == %{"n/a" => nil}
    end

    test "a resubmission carries an ok, never a fail or an unchecked" do
      {:ok, prior} =
        Checks.parse(["live:A=ok:fine", "live:B=fail:refused", "live:C=unchecked:no key"])

      assert {:ok, %{"live" => [carried]}} = Checks.carry(%{}, prior, "abc1234")
      assert %{"service" => "A", "result" => "ok", "carried_from" => "abc1234"} = carried

      {:ok, asked} = Checks.parse(["live:A=carried"])
      assert {:ok, %{"live" => [%{"result" => "ok"}]}} = Checks.carry(asked, prior, "abc1234")

      for s <- ~w(B C) do
        {:ok, asked} = Checks.parse(["live:#{s}=carried"])
        assert {:error, msg} = Checks.carry(asked, prior, "abc1234")
        assert msg =~ "live #{s} didn't pass"
      end

      {:ok, none} = Checks.parse(["live=n/a:the call was dropped"])
      assert Checks.carry(none, prior, "abc1234") == {:ok, none}
    end
  end

  describe "the prompt" do
    setup ctx, do: submitted(ctx, %{"verify_work" => true, "verify_live" => true})

    test "has the step and its parts, for a verifier and an audit", ctx do
      for prompt <- [
            Verified.verify_prompt(ctx.card, ctx.board),
            Verified.audit_prompt(ctx.card, ctx.board)
          ] do
        assert prompt =~ "The live check: does the running app work with the real services?"
        assert prompt =~ "$SLIPDOCK_LIVE_ENV"
        assert prompt =~ "keeps the tests offline is about the tests"
        assert prompt =~ "`live:<service>=ok|fail|unchecked:<what you saw, or why not>`"
      end
    end

    test "is as it was with the switch off, or with no change to run", ctx do
      refute Verified.verify_prompt(ctx.card, %{ctx.board | verify_live: false}) =~ "live"

      for change <- [[evidence_no_code: "a sweep"], [profile: "spike"]] do
        card = ctx.card |> Ecto.Changeset.change(change) |> Repo.update!()
        refute Verified.verify_prompt(card, ctx.board) =~ "The live check"
      end
    end
  end

  describe "a verdict with the switch on" do
    setup ctx, do: submitted(ctx, %{"verify_work" => true, "verify_live" => true})

    # The case this is for: every test passes against the builder's
    # stand-in, and the real service refuses the app's request.
    test "an agent's acceptance that says nothing of the live check is refused", ctx do
      assert %{"error" => msg} =
               ctx |> decide("accept", ["bar:1=ok", "suite=255:0"]) |> json_response(422)

      assert msg =~ "live:<service>=unchecked:<why>"
      assert Repo.get!(Card, ctx.card.id).verify_state == "pending"
    end

    test "a service that refuses the app's request can't be accepted, and rejects", ctx do
      checks = ["bar:1=ok", "suite=255:0", "live:OpenRouter=fail:#{@refused}"]

      assert %{"error" => msg} = ctx |> decide("accept", checks) |> json_response(422)
      assert msg =~ "the live check of OpenRouter"

      ctx |> decide("reject", checks) |> json_response(200)
      assert Repo.get!(Card, ctx.card.id).verify_state == "rejected"
      assert [%{cause: "rejected: the live check"}] = findings(ctx.card)
    end

    test "one it couldn't reach is accepted, kept as a finding and marked on the card", ctx do
      ctx
      |> decide("accept", ["bar:1=ok", "live:OpenRouter=unchecked:no OPENROUTER_API_KEY"])
      |> json_response(200)

      assert Repo.get!(Card, ctx.card.id).verify_state == "accepted"

      assert [%{cause: "not checked live: OpenRouter", source: "verification", text: text}] =
               findings(ctx.card)

      assert text =~ "no OPENROUTER_API_KEY"

      page =
        ctx.conn
        |> get(~p"/boards/#{ctx.board}/cards/#{ctx.card}")
        |> html_response(200)
        |> LazyHTML.from_document()

      assert page |> LazyHTML.query("#card-verify-check-1 .text-warning") |> Enum.count() == 1
    end

    test "ok and n/a are accepted with nothing kept", ctx do
      ctx |> decide("accept", ["live=n/a:only copy changed"]) |> json_response(200)
      assert Repo.get!(Card, ctx.card.id).verify_state == "accepted"
      assert findings(ctx.card) == []
    end

    test "a person's acceptance needs no live part", ctx do
      assert {:ok, _} =
               Verified.decide(ctx.card, "accept", %{}, Slipdock.Actor.web(ctx.user), ctx.user)
    end
  end

  describe "the switch" do
    test "off, an agent's acceptance is decided as before", ctx do
      ctx = submitted(ctx, %{"verify_work" => true}) |> Map.new() |> Map.merge(ctx)
      refute ctx.board.verify_live
      ctx |> decide("accept", ["bar:1=ok"]) |> json_response(200)
      assert Repo.get!(Card, ctx.card.id).verify_state == "accepted"
    end

    test "REST sets and shows it, the page saves it, and a card's subcards start with it", ctx do
      board = board_fixture(%{"name" => "Live", "code" => unique_code()}, owner: ctx.user)
      {:ok, board} = Boards.update_board(board, %{"verify_work" => true})

      json =
        ctx.conn
        |> put_req_header("accept", "application/json")
        |> patch(~p"/api/boards/#{board.code}", %{"verify_live" => true})
        |> json_response(200)

      assert json["board"]["verify_live"] == true

      card = card_fixture(hd(board.columns), %{"title" => "An epic"})
      {:ok, sub} = Boards.create_sub_board(card, hd(Boards.Templates.list_templates(nil)))
      assert Repo.get!(Board, sub.id).verify_live

      {:ok, view, _} = live(ctx.conn, agentic_path(board))
      view |> form("#agentic-form", board: %{"verify_live" => "false"}) |> render_submit()
      refute Repo.get!(Board, board.id).verify_live
    end
  end

  defp submitted(%{user: user}, settings) do
    board = board_fixture(%{"name" => "Live", "code" => unique_code()}, owner: user)
    {:ok, board} = Boards.update_board(board, settings)
    doing = Enum.find(board.columns, &(&1.category == "doing"))
    card = card_fixture(doing, %{"title" => "Statement import"})

    user
    |> agent("builder")
    |> patch(~p"/api/cards/#{card.id}", %{"completed" => true, "evidence_commit" => "abc1234"})
    |> json_response(200)

    [board: board, card: Repo.get!(Card, card.id), checker: agent(user, "checker")]
  end

  defp decide(ctx, decision, checks) do
    post(ctx.checker, ~p"/api/cards/#{ctx.card.id}/verify", %{
      "decision" => decision,
      "reason" => "Judged",
      "checks" => checks
    })
  end

  defp findings(card), do: Repo.all(from(f in Finding, where: f.card_id == ^card.id))

  defp agent(user, label) do
    {token, _} = Accounts.create_api_token(user, label)

    build_conn()
    |> put_req_header("accept", "application/json")
    |> put_req_header("authorization", "Bearer " <> token)
  end
end

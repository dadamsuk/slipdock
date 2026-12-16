defmodule Slipdock.Runners.RejectionTripTest do
  @moduledoc """
  The rejection trip (#4948, W-3963, `Slipdock.Runners.Backpressure`):
  when N of the tree's last M verify verdicts since the last resume are
  rejections, the pool that built the rejected card is paused with actor
  `threshold` and the numbers in its reason, an urgent alert goes on the
  root board and its owner gets an email. Only a person resumes, and a
  resume starts the count afresh.
  """
  use Slipdock.DataCase, async: true

  import Ecto.Query
  import Slipdock.Fixtures
  import Swoosh.TestAssertions

  alias Slipdock.{Actor, Boards, Repo, Runners, Verified}
  alias Slipdock.Automations.Alert
  alias Slipdock.Boards.{Card, Comment}
  alias Slipdock.Runners.{Backpressure, Pause}

  setup do
    owner = user_fixture("trip-owner-#{System.unique_integer([:positive])}@example.com")
    board = trip_board(owner, "Trips")
    {:ok, runner, _} = Runners.create_runner(board, %{"name" => "box", "pool" => "dev"})

    agent = fn label ->
      %{Actor.unknown() | kind: "agent", via: "mcp", user_id: owner.id, agent: label}
    end

    %{
      owner: owner,
      board: board,
      runner: runner,
      builder: agent.("builder"),
      checker: agent.("checker")
    }
  end

  # A tree that verifies, with its verify jobs on a pool of their own, no
  # rejection-limit wait in the way (#1779's) and a trip of 3 of 5.
  defp trip_board(owner, name, trip \\ %{"rejection_trip" => 3, "rejection_window" => 5}) do
    board = board_fixture(%{"name" => name, "code" => unique_code()}, owner: owner)

    {:ok, board} =
      Boards.update_board(
        board,
        Map.merge(
          %{"verify_work" => true, "verify_pool" => "check", "verify_rejection_limit" => 0},
          trip
        )
      )

    board
  end

  # One verdict on a fresh card of `board`'s first list, built by a runner
  # job of `pool` (none with `pool` nil): "accept" or "reject".
  defp verdict(ctx, decision, board \\ nil, pool \\ "dev") do
    board = board || ctx.board
    card = card_fixture(hd(Repo.preload(board, :columns).columns), %{"title" => "Work"})
    if pool, do: {:ok, _} = Runners.queue(card, %{pool: pool, kind: "claude", prompt: "build"})

    {:ok, card} =
      Boards.Cards.update_card(
        Repo.get!(Card, card.id),
        %{"completed" => true, "evidence" => "ran it"},
        actor: ctx.builder
      )

    assert card.verify_state == "pending"

    {:ok, _} =
      Verified.decide(
        Repo.get!(Card, card.id),
        decision,
        %{"reason" => "bar 1: the totals are wrong"},
        ctx.checker,
        ctx.owner
      )

    Repo.get!(Card, card.id)
  end

  defp verdicts(ctx, decisions, board \\ nil),
    do: Enum.map(decisions, &verdict(ctx, &1, board))

  defp alerts(board),
    do: Repo.all(from(a in Alert, where: a.board_id == ^board.id, order_by: [asc: a.id]))

  defp pauses(board), do: Repo.all(from(p in Pause, where: p.root_board_id == ^board.id))

  defp line(pause), do: Pause.line(Repo.preload(pause, :paused_by, force: true))

  defp age_verdicts(board) do
    cards = from(c in Card, where: c.board_id == ^board.id, select: c.id)

    from(cm in Comment, where: cm.card_id in subquery(cards))
    |> Repo.update_all(set: [inserted_at: DateTime.add(DateTime.utc_now(:second), -60)])
  end

  defp resume(ctx), do: Runners.resume(ctx.board, "dev", ctx.owner, Actor.web(ctx.owner))

  describe "3 of the last 5" do
    test "the third rejection in five verdicts pauses the pool, alerts and emails", ctx do
      [_, _, _, _] = verdicts(ctx, ~w(accept reject accept reject))
      assert pauses(ctx.board) == []
      assert alerts(ctx.board) == []

      last = verdict(ctx, "reject")

      assert [%Pause{pool: "dev", agent: "threshold", paused_by_id: nil} = pause] =
               pauses(ctx.board)

      assert line(pause) == "paused by threshold: 3 of the last 5 verdicts were rejections"
      assert Runners.pause_for(ctx.board.id, "dev").id == pause.id
      # Only the pool that built it: the tree and the verify pool go on.
      assert Runners.pause_for(ctx.board.id, "check") == nil
      assert Runners.claim(ctx.runner) == nil

      assert [alert] = alerts(ctx.board)
      assert alert.severity == "urgent"
      assert alert.card_id == last.id
      assert alert.title == "Runners paused: 3 of the last 5 verdicts were rejections"
      assert alert.body =~ "Pool dev on Trips is paused by its rejection trip (3 of the last 5"
      assert alert.body =~ "The last was card ##{last.id}"
      assert alert.body =~ "resuming starts the count afresh"

      assert_email_sent(fn email ->
        assert email.to == [{"", ctx.owner.email}]
        assert email.subject == alert.title
        assert email.text_body =~ "is paused by its rejection trip"
      end)
    end

    test "two rejections in five don't trip it", ctx do
      verdicts(ctx, ~w(reject accept accept reject accept))
      assert pauses(ctx.board) == []
      assert alerts(ctx.board) == []
      refute_email_sent()
    end

    test "the trip counts the rejections, not every verdict", ctx do
      # Five verdicts, three of them acceptances: never three rejections.
      verdicts(ctx, ~w(accept accept reject accept reject))
      assert pauses(ctx.board) == []
    end

    test "fewer verdicts than the window still trip at three, saying how many", ctx do
      verdicts(ctx, ~w(reject reject reject))
      assert [pause] = pauses(ctx.board)
      assert pause.reason == "3 of the last 3 verdicts were rejections"
    end

    test "only the last five count: older rejections fall out of the window", ctx do
      verdicts(ctx, ~w(reject reject accept accept accept accept))
      # The last five: accept ×4 and this one.
      verdict(ctx, "reject")
      assert pauses(ctx.board) == []
    end

    test "acceptances count in the window, pushing rejections out", ctx do
      # reject reject accept accept accept reject: the last five hold two.
      verdicts(ctx, ~w(reject reject accept accept accept reject))
      assert pauses(ctx.board) == []
    end

    test "a trip of 0 is off: no run of rejections pauses anything", ctx do
      {:ok, _} = Boards.update_board(ctx.board, %{"rejection_trip" => 0})
      verdicts(ctx, ~w(reject reject reject reject reject))
      assert pauses(ctx.board) == []
      assert alerts(ctx.board) == []
    end
  end

  describe "resuming" do
    test "only a person resumes; then the count starts afresh", ctx do
      verdicts(ctx, ~w(reject reject reject))
      assert [_] = pauses(ctx.board)

      bot = %{Actor.unknown() | kind: "agent", via: "mcp", user_id: ctx.owner.id, agent: "bot"}

      assert {:error, "only a person can resume" <> _} =
               Runners.resume(ctx.board, "dev", ctx.owner, bot)

      assert Runners.pause_for(ctx.board.id, "dev")

      # Decided a minute before the resume, not in its second.
      age_verdicts(ctx.board)
      assert {:ok, _} = resume(ctx)
      assert Runners.pause_for(ctx.board.id, "dev") == nil

      # Two more: with the three before the resume they'd be five of five.
      verdicts(ctx, ~w(reject reject))
      assert Runners.pause_for(ctx.board.id, "dev") == nil

      verdict(ctx, "reject")

      assert %Pause{reason: "3 of the last 3 verdicts were rejections"} =
               Runners.pause_for(ctx.board.id, "dev")

      assert length(alerts(ctx.board)) == 2
    end

    test "a verdict in the second of the resume counts; one before it doesn't", ctx do
      [a, b, c] = verdicts(ctx, ~w(reject reject reject))
      {:ok, pause} = resume(ctx)
      at = DateTime.add(pause.resumed_at, -60)
      {1, _} = Repo.update_all(where(Pause, id: ^pause.id), set: [resumed_at: at])

      decision = fn card ->
        from(cm in Comment, where: cm.card_id == ^card.id and like(cm.body, "**Rejected** by%"))
      end

      Repo.update_all(decision.(a), set: [inserted_at: DateTime.add(at, -1)])
      Repo.update_all(decision.(b), set: [inserted_at: DateTime.add(at, -1)])
      # Exactly when it was resumed: after it, as far as anyone can tell.
      Repo.update_all(decision.(c), set: [inserted_at: at])

      verdict(ctx, "reject")
      assert Runners.pause_for(ctx.board.id, "dev") == nil

      verdict(ctx, "reject")

      assert %Pause{reason: "3 of the last 3 verdicts were rejections"} =
               Runners.pause_for(ctx.board.id, "dev")
    end
  end

  describe "the order" do
    test "the newest verdicts count, not the oldest", ctx do
      {:ok, off} = Boards.update_board(ctx.board, %{"rejection_trip" => 0})
      history = verdicts(ctx, ~w(reject reject reject accept accept accept accept))
      # A second apart, oldest first, ten minutes ago.
      history
      |> Enum.with_index()
      |> Enum.each(fn {card, i} ->
        at = DateTime.add(DateTime.utc_now(:second), i - 600)
        Repo.update_all(where(Comment, card_id: ^card.id), set: [inserted_at: at])
      end)

      {:ok, _} = Boards.update_board(off, %{"rejection_trip" => 3})
      assert Backpressure.rejection_trip(Boards.get_board!(ctx.board.id)) == {3, 5}
      # The newest five: this one and four acceptances.
      verdict(ctx, "reject")
      assert pauses(ctx.board) == []
      # The oldest five would have held three.
      verdicts(ctx, ~w(reject reject))
      assert [%Pause{reason: "3 of the last 5 verdicts were rejections"}] = pauses(ctx.board)
    end

    test "only the newest resume cuts the count", ctx do
      now = DateTime.utc_now(:second)

      for ago <- [3600, 60] do
        Repo.insert!(%Pause{
          root_board_id: ctx.board.id,
          pool: "dev",
          reason: "earlier",
          resumed_at: DateTime.add(now, -ago)
        })
      end

      # Two rejections between the two resumes: before the newest, so out.
      for card <- verdicts(ctx, ~w(reject reject)) do
        Repo.update_all(where(Comment, card_id: ^card.id),
          set: [inserted_at: DateTime.add(now, -120)]
        )
      end

      verdict(ctx, "reject")
      assert Runners.pause_for(ctx.board.id, "dev") == nil
    end

    test "the pool of the card's newest build job is the one paused", ctx do
      verdicts(ctx, ~w(reject reject))
      card = card_fixture(hd(ctx.board.columns), %{"title" => "Twice built"})
      {:ok, first} = Runners.queue(card, %{pool: "ops", kind: "claude", prompt: "build"})
      {1, _} = Repo.update_all(where(Runners.Job, id: ^first.id), set: [status: "done"])
      {:ok, _} = Runners.queue(card, %{pool: "dev", kind: "claude", prompt: "again"})

      {:ok, _} =
        Boards.Cards.update_card(
          Repo.get!(Card, card.id),
          %{"completed" => true, "evidence" => "ran it"},
          actor: ctx.builder
        )

      {:ok, _} =
        Verified.decide(
          Repo.get!(Card, card.id),
          "reject",
          %{"reason" => "bar 1: still wrong"},
          ctx.checker,
          ctx.owner
        )

      assert [%Pause{pool: "dev"}] = pauses(ctx.board)
    end
  end

  describe "the tree" do
    test "another tree's verdicts are its own", ctx do
      other = trip_board(ctx.owner, "Elsewhere")
      verdicts(ctx, ~w(reject reject reject), other)
      assert [%Pause{}] = pauses(other)

      verdicts(ctx, ~w(reject reject))
      assert pauses(ctx.board) == []
    end

    test "a sub-board's verdicts count towards its root's trip", ctx do
      epic = card_fixture(hd(ctx.board.columns), %{"title" => "Epic"})
      {:ok, t} = Boards.Templates.find_template(nil, "Simple")
      {:ok, sub} = sub_board(epic, t)

      verdicts(ctx, ~w(reject reject))
      verdict(ctx, "reject", sub)

      assert [%Pause{pool: "dev", root_board_id: root_id}] = pauses(ctx.board)
      assert root_id == ctx.board.id
      assert Backpressure.rejection_trip(sub) == {3, 5}
    end

    test "a card no runner built pauses the whole tree", ctx do
      verdicts(ctx, ~w(reject reject))
      verdict(ctx, "reject", nil, nil)

      assert [%Pause{pool: nil, agent: "threshold"}] = pauses(ctx.board)
    end

    test "a pool already paused stays as it was: no second pause or alert", ctx do
      {:ok, before} =
        Runners.pause(ctx.board, %{"pool" => "dev", "reason" => "bad deploy"}, ctx.owner)

      verdicts(ctx, ~w(reject reject reject))
      assert [%Pause{id: id}] = pauses(ctx.board)
      assert id == before.id
      assert alerts(ctx.board) == []
    end

    test "a whole tree paused holds the pool too: nothing more", ctx do
      {:ok, _} = Runners.pause(ctx.board, %{"reason" => "bad deploy"}, ctx.owner)
      verdicts(ctx, ~w(reject reject reject))
      assert [%Pause{pool: nil}] = pauses(ctx.board)
      assert alerts(ctx.board) == []
    end

    test "a root with no owner still pauses and alerts, with nobody to email", ctx do
      [_, last] = verdicts(ctx, ~w(reject reject))
      {1, _} = Repo.update_all(where(Boards.Board, id: ^ctx.board.id), set: [owner_id: nil])
      Repo.insert!(%Comment{card_id: last.id, body: "**Rejected** by someone.\n\nbar 1"})

      assert {:tripped, %Pause{}} = Backpressure.after_rejection(last)
      assert [%Pause{}] = pauses(ctx.board)
      assert [%Alert{}] = alerts(ctx.board)
      refute_email_sent()
    end
  end

  describe "the setting" do
    test "defaults to off over a window of 10", ctx do
      board = board_fixture(%{"name" => "Plain", "code" => unique_code()}, owner: ctx.owner)
      assert Backpressure.rejection_trip(board) == {0, 10}
    end

    test "blank is off, and a blank window the default", ctx do
      {:ok, board} =
        Boards.update_board(ctx.board, %{"rejection_trip" => "", "rejection_window" => ""})

      assert {board.rejection_trip, board.rejection_window} == {0, 10}

      # As a JSON null is.
      {:ok, board} =
        Boards.update_board(ctx.board, %{"rejection_trip" => nil, "rejection_window" => nil})

      assert {board.rejection_trip, board.rejection_window} == {0, 10}
    end

    test "is checked: 0 to 100, a window of 1 to 100, never more than the window", ctx do
      for {attrs, field} <- [
            {%{"rejection_trip" => -1}, :rejection_trip},
            {%{"rejection_trip" => 101, "rejection_window" => 100}, :rejection_trip},
            {%{"rejection_window" => 0, "rejection_trip" => 0}, :rejection_window},
            {%{"rejection_window" => 101}, :rejection_window},
            {%{"rejection_trip" => 6, "rejection_window" => 5}, :rejection_trip}
          ] do
        assert {:error, cs} = Boards.update_board(ctx.board, attrs)
        assert Keyword.has_key?(cs.errors, field), inspect({attrs, cs.errors})
      end

      for attrs <- [
            %{"rejection_trip" => 100, "rejection_window" => 100},
            %{"rejection_trip" => 1, "rejection_window" => 1},
            %{"rejection_trip" => 5, "rejection_window" => 5}
          ] do
        assert {:ok, _} = Boards.update_board(ctx.board, attrs), inspect(attrs)
      end
    end

    test "a sub-board refuses both: they are the root's", ctx do
      epic = card_fixture(hd(ctx.board.columns), %{"title" => "Epic"})
      {:ok, t} = Boards.Templates.find_template(nil, "Simple")
      {:ok, sub} = sub_board(epic, t)

      for field <- ~w(rejection_trip rejection_window) do
        assert {:error, cs} = Boards.update_board(sub, %{field => 2})
        assert {"is set on the tree's root board" <> _, _} = cs.errors[String.to_atom(field)]
      end
    end
  end
end

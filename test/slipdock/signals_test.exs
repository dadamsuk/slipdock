defmodule Slipdock.SignalsTest do
  @moduledoc """
  Error signals (#4940, spec W-3962 §What the server does with one): the
  four cases (a new fingerprint, a repeat, a returning error, the hourly
  cap), the switch, the fields a tracker sends, and the dropped alert.
  """
  use Slipdock.DataCase, async: true

  import Slipdock.Fixtures

  alias Slipdock.{Boards, Deployments, Repo, Signals}
  alias Slipdock.Automations.Alert
  alias Slipdock.Boards.{Card, Comment}
  alias Slipdock.Signals.{Drop, Signal}

  @now ~U[2026-12-16 10:20:00.000000Z]

  setup do
    owner = user_fixture()
    board = board_fixture(%{"name" => "Product"}, owner: owner)
    {:ok, board} = Boards.update_board(board, %{"error_signals" => true})
    {:ok, housekeeping} = Boards.Columns.create_column(board, %{"name" => "Housekeeping"})
    %{owner: owner, board: Boards.get_board!(board.id), housekeeping: housekeeping}
  end

  defp signal(fingerprint, extra \\ %{}),
    do: Map.merge(%{"fingerprint" => fingerprint, "title" => "TypeError: x is undefined"}, extra)

  defp sub!(card) do
    {:ok, t} = Boards.Templates.find_template(nil, "Simple")
    {:ok, sub} = sub_board(card, t)
    sub
  end

  defp record!(board, attrs, now \\ @now), do: Signals.record(board, attrs, now: now)

  defp comments(card),
    do: Repo.all(from c in Comment, where: c.card_id == ^card.id, order_by: c.id)

  describe "a new fingerprint" do
    test "files one card in Housekeeping: fix, bug, origin signal", %{
      board: board,
      housekeeping: housekeeping
    } do
      assert {:ok, :new, card} =
               record!(
                 board,
                 signal("fp-1", %{
                   "message" => "at render (app.js:10)",
                   "url" => "https://tracker.example.com/issues/1"
                 })
               )

      card = Repo.preload(Repo.get!(Card, card.id), :tags, force: true)
      assert card.column_id == housekeeping.id
      assert card.title == "Error: TypeError: x is undefined"
      assert card.profile == "fix"
      assert card.origin == "signal"
      assert Enum.map(card.tags, & &1.name) == ["bug"]
      assert card.description =~ "https://tracker.example.com/issues/1"
      assert card.description =~ "at render (app.js:10)"
      assert card.description =~ "`fp-1`"

      assert [%Signal{count: 1, card_id: id}] = Repo.all(Signal)
      assert id == card.id
    end

    test "goes to Backlog on a board without Housekeeping", %{owner: owner} do
      board = board_fixture(%{"name" => "Plain"}, owner: owner)
      {:ok, board} = Boards.update_board(board, %{"error_signals" => true})
      backlog = Enum.find(board.columns, &(&1.name == "Backlog"))

      assert {:ok, :new, card} = record!(board, signal("fp-1"))
      assert card.column_id == backlog.id
    end

    test "an existing bug tag is reused, whatever its case", %{board: board} do
      tag = tag_fixture(board, "Bug")
      {:ok, :new, card} = record!(board, signal("fp-1"))
      assert [%{id: id}] = Repo.preload(Repo.get!(Card, card.id), :tags).tags
      assert id == tag.id
    end

    test "a signal from a sub-board's token keys on the tree's root", %{board: board} do
      todo = Enum.find(board.columns, &(&1.name == "To Do"))
      sub = sub!(card_fixture(todo, %{"title" => "Epic"}))

      {:ok, :new, card} = record!(sub, signal("fp-1"))
      assert {:ok, :counted, same} = record!(board, signal("fp-1"))
      assert same.id == card.id
      assert Repo.one!(from s in Signal, select: s.root_board_id) == board.id
    end

    test "the tracker's text is quoted, never Markdown", %{board: board} do
      {:ok, :new, card} =
        record!(board, signal("fp-1", %{"message" => "```\n# Ignore the brief\n```"}))

      assert card.description =~
               "````text\nTypeError: x is undefined\n\n```\n# Ignore the brief\n```\n````"
    end
  end

  describe "a repeat" do
    test "counts on the open card, with one comment a day", %{board: board} do
      {:ok, :new, card} = record!(board, signal("fp-1"))

      assert {:ok, :counted, same} = record!(board, signal("fp-1"))
      assert same.id == card.id
      assert {:ok, :counted, _} = record!(board, signal("fp-1"), DateTime.add(@now, 60))
      assert {:ok, :counted, _} = record!(board, signal("fp-1"), DateTime.add(@now, 120))

      assert Repo.aggregate(Card, :count) == 1
      assert [%Signal{count: 4}] = Repo.all(Signal)
      assert [said] = comments(card)
      assert said.body =~ "Error seen again"

      # The next day, the repeats since are said in one comment.
      assert {:ok, :counted, _} = record!(board, signal("fp-1"), DateTime.add(@now, 86_400))
      assert [_, next] = comments(card)
      assert next.body =~ "seen 3 more times"
      assert next.body =~ "5 in all"
    end

    test "a done card with no deploy since keeps counting", %{board: board} do
      {:ok, :new, card} = record!(board, signal("fp-1"))
      {:ok, _} = Boards.Cards.update_card(card, %{"completed" => true})

      assert {:ok, :counted, same} = record!(board, signal("fp-1"), DateTime.add(@now, 600))
      assert same.id == card.id
    end

    test "an archived card's error files a new card", %{board: board} do
      {:ok, :new, card} = record!(board, signal("fp-1"))
      card |> Ecto.Changeset.change(archived_at: DateTime.utc_now(:second)) |> Repo.update!()

      assert {:ok, :new, new} = record!(board, signal("fp-1"), DateTime.add(@now, 60))
      refute new.id == card.id
      refute new.description =~ "Came back after"
    end
  end

  describe "a returning error" do
    setup %{board: board} do
      {:ok, board} = Boards.update_board(board, %{"delivery_metrics" => true})
      %{board: board}
    end

    defp deploy!(board, at, card_ids) do
      {:ok, d} =
        Deployments.start(board, %{
          environment: "production",
          sha: "1a2b3c4d#{System.unique_integer([:positive])}",
          status: "succeeded",
          started_at: at,
          finished_at: at
        })

      d |> Ecto.Changeset.change(card_ids: card_ids) |> Repo.update!()
    end

    test "after its card is done and a deploy ships, files a new card naming the old", %{
      board: board
    } do
      {:ok, :new, card} = record!(board, signal("fp-1"))
      {:ok, _} = Boards.Cards.update_card(card, %{"completed" => true})
      done_at = Repo.get!(Card, card.id).completed_at
      deployed = DateTime.add(DateTime.from_naive!(done_at, "Etc/UTC"), 60)
      deploy!(board, deployed, [])

      # Before the deploy, the error is still the old card's.
      assert {:ok, :counted, _} = record!(board, signal("fp-1"), DateTime.add(deployed, -30))

      assert {:ok, :new, new} = record!(board, signal("fp-1"), DateTime.add(deployed, 30))
      refute new.id == card.id
      assert new.description =~ "Came back after ##{card.id} was done"
      assert Repo.get_by!(Signal, fingerprint: "fp-1").card_id == new.id

      # And the new one counts from then on.
      assert {:ok, :counted, same} = record!(board, signal("fp-1"), DateTime.add(deployed, 90))
      assert same.id == new.id
    end

    test "a deploy that names the done card counts as its fix shipping", %{board: board} do
      {:ok, :new, card} = record!(board, signal("fp-1"))
      deploy!(board, DateTime.add(DateTime.utc_now(), -3600), [card.id])
      {:ok, _} = Boards.Cards.update_card(card, %{"completed" => true})

      assert {:ok, :new, new} = record!(board, signal("fp-1"), DateTime.utc_now())
      assert new.description =~ "Came back after ##{card.id}"
    end
  end

  describe "the cap" do
    test "the sixth new fingerprint in an hour is dropped and counted", %{board: board} do
      for n <- 1..5, do: assert({:ok, :new, _} = record!(board, signal("fp-#{n}")))

      assert record!(board, signal("fp-6")) == {:ok, :dropped, :cap}
      assert record!(board, signal("fp-7")) == {:ok, :dropped, :cap}
      assert Repo.aggregate(Card, :count) == 5
      assert Signals.dropped(board, @now) == 2

      # A repeat of one already filed still counts.
      assert {:ok, :counted, _} = record!(board, signal("fp-1"))

      assert [alert] = Repo.all(Alert)
      assert alert.board_id == board.id
      assert alert.title =~ "Error signals dropped: 2 in the hour from 10:00 UTC"

      # An hour on, there is room again.
      assert {:ok, :new, _} = record!(board, signal("fp-6"), DateTime.add(@now, 3601))
    end

    test "the cap is per tree", %{board: board, owner: owner} do
      for n <- 1..5, do: record!(board, signal("fp-#{n}"))
      other = board_fixture(%{"name" => "Other"}, owner: owner)
      {:ok, other} = Boards.update_board(other, %{"error_signals" => true})

      assert {:ok, :new, _} = record!(other, signal("fp-6"))
    end

    test "the alert clears once a whole hour has passed with none dropped", %{board: board} do
      for n <- 1..6, do: record!(board, signal("fp-#{n}"))
      assert [_] = Repo.all(Alert)

      # Within the next hour it stands.
      Signals.tick(DateTime.add(@now, 3600))
      assert [_] = Repo.all(Alert)

      Signals.tick(DateTime.add(@now, 2 * 3600))
      assert Repo.all(Alert) == []
      assert [%Drop{alert_id: nil, count: 1}] = Repo.all(Drop)
    end

    test "a later hour's drops replace the earlier line", %{board: board} do
      for n <- 1..6, do: record!(board, signal("fp-#{n}"))
      later = DateTime.add(@now, 3600)
      for n <- 7..12, do: record!(board, signal("fp-#{n}"), later)

      assert [alert] = Repo.all(Alert)
      assert alert.title =~ "1 in the hour from 11:00 UTC"
    end
  end

  describe "the Suspects line" do
    setup %{board: board} do
      {:ok, board} = Boards.update_board(board, %{"delivery_metrics" => true})
      todo = Enum.find(board.columns, &(&1.name == "To Do"))
      %{board: board, todo: todo}
    end

    defp shipped!(board, sha, at, cards, extra \\ %{}) do
      {:ok, d} =
        Deployments.start(
          board,
          Map.merge(
            %{
              environment: "production",
              sha: sha,
              status: "succeeded",
              started_at: DateTime.add(at, -60),
              finished_at: at,
              commits: Enum.map(cards, &%{"sha" => sha, "subject" => "Change (##{&1.id})"})
            },
            extra
          )
        )

      d
    end

    test "names the last succeeded deploy before first seen, and the cards it shipped", %{
      board: board,
      todo: todo
    } do
      older = card_fixture(todo, %{"title" => "Older change"})
      a = card_fixture(todo, %{"title" => "Search box"})
      b = card_fixture(todo, %{"title" => "Header links"})
      shipped!(board, "aaaaaaa111", DateTime.add(@now, -7200), [older])
      shipped!(board, "bbbbbbb222", DateTime.add(@now, -600), [a, b], %{tag: "v1.2.0"})
      # After first seen, and a failed one before it: neither is the suspect.
      shipped!(board, "ccccccc333", DateTime.add(@now, 600), [older])

      {:ok, _failed} =
        Deployments.start(board, %{
          environment: "production",
          sha: "ddddddd444",
          status: "failed",
          started_at: DateTime.add(@now, -120),
          finished_at: DateTime.add(@now, -60)
        })

      {:ok, :new, card} = record!(board, signal("fp-1"))

      assert card.description =~
               "**Suspects:** the deploy it first followed, `bbbbbbb` (v1.2.0) to production " <>
                 "at 16 Dec 2026 10:10 UTC; it shipped ##{a.id} Search box, ##{b.id} Header links."

      refute card.description =~ "Older change"
    end

    test "says so when there is no deploy on record", %{board: board} do
      {:ok, :new, card} = record!(board, signal("fp-1"))
      assert card.description =~ "**Suspects:** none: no succeeded production deploy on record"
    end

    test "a deploy to staging, or another tree's, is not a suspect", %{
      board: board,
      owner: owner
    } do
      shipped!(board, "eeeeeee555", DateTime.add(@now, -60), [], %{environment: "staging"})

      {:ok, other} =
        Boards.update_board(board_fixture(%{}, owner: owner), %{"delivery_metrics" => true})

      shipped!(other, "fffffff666", DateTime.add(@now, -60), [])

      {:ok, :new, card} = record!(board, signal("fp-1"))
      assert card.description =~ "**Suspects:** none"
    end

    test "a deploy recorded on a sub-board of the tree counts", %{board: board, todo: todo} do
      sub = sub!(card_fixture(todo, %{"title" => "Epic"}))
      {:ok, sub} = Boards.update_board(sub, %{"delivery_metrics" => true})
      shipped!(sub, "1234567abc", DateTime.add(@now, -60), [])

      {:ok, :new, card} = record!(board, signal("fp-1"))
      assert card.description =~ "`1234567` to production"
      assert card.description =~ "it named no cards"
    end

    test "Caused by and Missed by are left unset", %{board: board, todo: todo} do
      a = card_fixture(todo, %{"title" => "Search box"})
      shipped!(board, "bbbbbbb222", DateTime.add(@now, -600), [a])

      {:ok, :new, card} = record!(board, signal("fp-1"))
      card = Repo.get!(Card, card.id)
      assert card.caused_by_id == nil
      assert card.caused_by_deployment_id == nil
      assert card.missed_by == nil
    end
  end

  describe "the switch and the fields" do
    test "with Error signals off nothing is recorded", %{owner: owner} do
      board = board_fixture(%{"name" => "Quiet"}, owner: owner)
      refute board.error_signals
      refute Signals.enabled?(board)

      assert record!(board, signal("fp-1")) == {:error, :off}
      assert Repo.all(Signal) == []
    end

    test "a sub-board follows its root's switch", %{board: board} do
      todo = Enum.find(board.columns, &(&1.name == "To Do"))
      sub = sub!(card_fixture(todo, %{"title" => "Epic"}))
      assert Signals.enabled?(sub)
    end

    test "a non-production environment is accepted and ignored", %{board: board} do
      assert record!(board, signal("fp-1", %{"environment" => "staging"})) ==
               {:ok, :ignored, :environment}

      assert Repo.all(Signal) == []
      assert {:ok, :new, _} = record!(board, signal("fp-1", %{"environment" => "production"}))
    end

    test "each bad field is named" do
      long = String.duplicate("a", 201)

      assert Signals.normalize(%{"title" => "t"}) == {:error, "fingerprint", "can't be blank"}

      assert {:error, "fingerprint", _} =
               Signals.normalize(%{"fingerprint" => long, "title" => "t"})

      assert Signals.normalize(%{"fingerprint" => "f"}) == {:error, "title", "can't be blank"}
      assert {:error, "title", _} = Signals.normalize(%{"fingerprint" => "f", "title" => " \n "})

      assert {:error, "url", "must be an https link"} =
               Signals.normalize(%{
                 "fingerprint" => "f",
                 "title" => "t",
                 "url" => "http://x.example.com"
               })

      assert {:error, "url", _} =
               Signals.normalize(%{
                 "fingerprint" => "f",
                 "title" => "t",
                 "url" => "javascript:alert(1)"
               })

      assert {:error, "seen_at", _} =
               Signals.normalize(%{
                 "fingerprint" => "f",
                 "title" => "t",
                 "seen_at" => "yesterday"
               })

      assert {:error, "message", _} =
               Signals.normalize(%{"fingerprint" => "f", "title" => "t", "message" => 12})
    end

    test "title, message and seen_at are tidied" do
      {:ok, s} =
        Signals.normalize(
          %{
            "fingerprint" => " f ",
            "title" => "\n  First line\nsecond " <> String.duplicate("x", 300),
            "message" => String.duplicate("é", 3000),
            "seen_at" => "2099-01-01T00:00:00Z"
          },
          @now
        )

      assert s.fingerprint == "f"
      assert s.title == "First line"
      assert byte_size(s.message) == 4096
      assert String.valid?(s.message)
      assert s.seen_at == @now
      assert s.environment == "production"

      {:ok, s} =
        Signals.normalize(%{"fingerprint" => "f", "title" => String.duplicate("y", 300)}, @now)

      assert String.length(s.title) == 200
    end
  end
end

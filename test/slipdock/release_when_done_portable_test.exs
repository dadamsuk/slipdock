defmodule Slipdock.ReleaseWhenDonePortableTest do
  @moduledoc "A card marked Release when done (#4182) stays marked through a portable export and import."
  # Sync, as the other import tests: imports derive board codes.
  use Slipdock.DataCase, async: false

  import Slipdock.Fixtures

  alias Slipdock.{Boards, Portable, Repo}
  alias Slipdock.Boards.Card

  test "the export carries it, and the import keeps it; an unmarked card stays unmarked" do
    owner = user_fixture("rwd-owner@example.com")
    board = board_fixture(%{"name" => "Ship", "code" => unique_code()}, owner: owner)
    [_backlog, todo | _] = board.columns
    card_fixture(todo, %{"title" => "Marked", "release_when_done" => true})
    card_fixture(todo, %{"title" => "Plain"})

    document = Portable.export(owner, boards: [board])
    [tree] = document.boards

    assert %{"Marked" => true, "Plain" => false} ==
             Map.new(tree.cards, &{&1.title, &1.release_when_done})

    {:ok, report} = Portable.import(owner, Jason.encode!(document))
    imported = Boards.get_board!(hd(report.boards).id)

    marks =
      imported
      |> Boards.Cards.list_cards(%{})
      |> Map.new(&{&1.title, Repo.get!(Card, &1.id).release_when_done})

    assert marks == %{"Marked" => true, "Plain" => false}
  end
end

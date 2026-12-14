defmodule Slipdock.InGlancePortableTest do
  @moduledoc """
  A board's *Include in At a glance* (`in_glance`, #4754) goes out with a
  portable export and comes back in; an export from before it imports as on.
  """
  # Sync, as the other import tests: imports derive board codes.
  use Slipdock.DataCase, async: false

  import Slipdock.Fixtures

  alias Slipdock.{Boards, Portable}

  test "a board switched off comes back off; one without the field comes back on" do
    owner = user_fixture("owner@example.com")
    board = board_fixture(%{"name" => "Demo", "code" => unique_code()}, owner: owner)
    {:ok, board} = Boards.update_board(board, %{"in_glance" => false})

    document = Portable.export(owner, boards: [board])
    [tree] = document.boards
    assert tree.root.in_glance == false

    {:ok, report} = Portable.import(owner, Jason.encode!(document))
    refute Boards.get_board!(hd(report.boards).id).in_glance

    older =
      update_in(document.boards, fn [t] -> [update_in(t.root, &Map.delete(&1, :in_glance))] end)

    {:ok, report} = Portable.import(owner, Jason.encode!(older))
    assert Boards.get_board!(hd(report.boards).id).in_glance
  end
end

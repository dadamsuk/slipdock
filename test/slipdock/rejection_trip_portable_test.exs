defmodule Slipdock.RejectionTripPortableTest do
  @moduledoc "A root board's rejection trip (#4948) goes out with a portable export and comes back in."
  # Sync, as the other import tests: imports derive board codes.
  use Slipdock.DataCase, async: false

  import Slipdock.Fixtures

  alias Slipdock.Boards

  setup do
    user = user_fixture("trip-port-#{System.unique_integer([:positive])}@example.com")
    board = board_fixture(%{"name" => "Trips", "code" => unique_code()}, owner: user)

    {:ok, board} =
      Boards.update_board(board, %{"rejection_trip" => 3, "rejection_window" => 5})

    %{user: user, document: Slipdock.Portable.export(user, boards: [board])}
  end

  defp imported(user, document, trip, window) do
    document =
      update_in(document.boards, fn [t] ->
        [update_in(t.root, &Map.merge(&1, %{rejection_trip: trip, rejection_window: window}))]
      end)

    {:ok, report} = Slipdock.Portable.import(user, Jason.encode!(document))
    board = Boards.get_board!(hd(report.boards).id)
    {board.rejection_trip, board.rejection_window}
  end

  test "a root's trip goes out and comes back", %{user: user, document: document} do
    [tree] = document.boards
    assert {tree.root.rejection_trip, tree.root.rejection_window} == {3, 5}

    {:ok, report} = Slipdock.Portable.import(user, Jason.encode!(document))
    board = Boards.get_board!(hd(report.boards).id)
    assert {board.rejection_trip, board.rejection_window} == {3, 5}
  end

  test "the edges it takes", %{user: user, document: document} do
    assert imported(user, document, 0, 1) == {0, 1}
    assert imported(user, document, 100, 100) == {100, 100}
  end

  test "one it doesn't take is off, over the default window", %{user: user, document: d} do
    for {trip, window} <- [
          {-1, 5},
          {0, 0},
          {3, 101},
          {6, 5},
          {2.5, 5},
          {3, 5.5},
          {nil, nil},
          {"3", 5}
        ] do
      assert imported(user, d, trip, window) == {0, 10}, inspect({trip, window})
    end
  end
end

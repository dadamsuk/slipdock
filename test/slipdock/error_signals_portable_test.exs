defmodule Slipdock.ErrorSignalsPortableTest do
  @moduledoc "A root board's Error signals switch (#4941) goes out with a portable export and comes back in."
  # Sync, as the other import tests: imports derive board codes.
  use Slipdock.DataCase, async: false

  import Slipdock.Fixtures

  alias Slipdock.Boards

  setup do
    user = user_fixture("signals-port-#{System.unique_integer([:positive])}@example.com")
    board = board_fixture(%{"name" => "Signals", "code" => unique_code()}, owner: user)
    {:ok, board} = Boards.update_board(board, %{"error_signals" => true})
    %{user: user, document: Slipdock.Portable.export(user, boards: [board])}
  end

  defp imported(user, document, value) do
    document =
      update_in(document.boards, fn [t] ->
        [update_in(t.root, &Map.put(&1, :error_signals, value))]
      end)

    {:ok, report} = Slipdock.Portable.import(user, Jason.encode!(document))
    Boards.get_board!(hd(report.boards).id).error_signals
  end

  test "a root's switch goes out and comes back", %{user: user, document: document} do
    [tree] = document.boards
    assert tree.root.error_signals == true

    {:ok, report} = Slipdock.Portable.import(user, Jason.encode!(document))
    assert Boards.get_board!(hd(report.boards).id).error_signals == true
  end

  test "anything but true is off", %{user: user, document: document} do
    for value <- [false, nil, "true", 1] do
      assert imported(user, document, value) == false, inspect(value)
    end
  end
end

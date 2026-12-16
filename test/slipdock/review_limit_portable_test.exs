defmodule Slipdock.ReviewLimitPortableTest do
  @moduledoc "A root board's review limit (#4947) goes out with a portable export and comes back in."
  # Sync, as the other import tests: imports derive board codes.
  use Slipdock.DataCase, async: false

  import Slipdock.Fixtures

  alias Slipdock.Boards

  test "a root's limit comes back; one it doesn't take is off" do
    user = user_fixture("review-port-#{System.unique_integer([:positive])}@example.com")
    board = board_fixture(%{"name" => "Pressure", "code" => unique_code()}, owner: user)
    {:ok, board} = Boards.update_board(board, %{"review_limit" => 8})

    document = Slipdock.Portable.export(user, boards: [board])
    [tree] = document.boards
    assert tree.root.review_limit == 8

    {:ok, report} = Slipdock.Portable.import(user, Jason.encode!(document))
    assert Boards.get_board!(hd(report.boards).id).review_limit == 8

    odd = update_in(document.boards, fn [t] -> [put_in(t.root[:review_limit], -4)] end)
    {:ok, report} = Slipdock.Portable.import(user, Jason.encode!(odd))
    assert Boards.get_board!(hd(report.boards).id).review_limit == 0
  end
end

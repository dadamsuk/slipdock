defmodule Slipdock.WorkWaitingUnownedTest do
  @moduledoc """
  Waiting on you's "In progress with nobody on it" (`needs_owner`) is a
  setting of the tree's top board, off by default (#4373): with it off a
  card sitting unowned in a doing list puts nothing on its owner's list,
  with it on it does, and a sub-board's own value is never asked.
  """
  use Slipdock.DataCase, async: true

  import Ecto.Query
  import Slipdock.Fixtures

  alias Slipdock.{Boards, Repo, Work}
  alias Slipdock.Boards.{Board, CardMove}

  setup do
    owner = user_fixture("unowned-owner@example.com")
    board = board_fixture(%{"name" => "Unowned"}, owner: owner)
    [_backlog, todo, doing, _done] = board.columns
    %{owner: owner, board: board, todo: todo, doing: doing}
  end

  defp entered(card, seconds) do
    at = DateTime.add(DateTime.utc_now(), -seconds, :second)
    from(m in CardMove, where: m.card_id == ^card.id) |> Repo.update_all(set: [inserted_at: at])
  end

  defp turn(board, on),
    do: Repo.update_all(from(b in Board, where: b.id == ^board.id), set: [waiting_unowned: on])

  defp reasons(user), do: user |> Work.waiting_on_me() |> Enum.map(&{&1.card.id, &1.reason})

  test "a new board has the check off", ctx do
    refute Boards.get_board!(ctx.board.id).waiting_unowned
  end

  test "off: a card two hours into Doing with nobody on it is not on the list", ctx do
    card = card_fixture(ctx.doing)
    entered(card, 7200)

    assert reasons(ctx.owner) == []
    assert Work.waiting_count(ctx.owner) == 0
  end

  test "on: the same card needs an owner", ctx do
    turn(ctx.board, true)
    card = card_fixture(ctx.doing)
    entered(card, 7200)

    assert reasons(ctx.owner) == [{card.id, "needs_owner"}]
    assert Work.waiting_count(ctx.owner) == 1
  end

  test "off leaves the other reasons alone", ctx do
    card = card_fixture(ctx.doing)
    entered(card, 7200)
    {:ok, _} = Slipdock.Runners.queue(card, %{pool: "dev", kind: "claude", prompt: "go"})

    from(j in Slipdock.Runners.Job, where: j.card_id == ^card.id)
    |> Repo.update_all(set: [status: "failed", finished_at: DateTime.utc_now(:second)])

    assert reasons(ctx.owner) == [{card.id, "failed"}]
  end

  test "a sub-board's cards follow the top board, not the sub-board's own value", ctx do
    epic = card_fixture(ctx.todo, %{"title" => "Epic"})
    {:ok, t} = Boards.Templates.find_template(nil, "Simple")
    {:ok, sub} = sub_board(epic, t)
    sub = Boards.get_board!(sub.id)
    sub_doing = Enum.find(sub.columns, &(&1.name == "Doing"))
    card = card_fixture(sub_doing)
    entered(card, 7200)

    turn(sub, true)
    assert reasons(ctx.owner) == []

    turn(sub, false)
    turn(ctx.board, true)
    assert reasons(ctx.owner) == [{card.id, "needs_owner"}]
  end

  test "each tree its own: one on, one off", ctx do
    turn(ctx.board, true)
    other = board_fixture(%{"name" => "Quiet"}, owner: ctx.owner)
    quiet = card_fixture(Enum.at(other.columns, 2))
    loud = card_fixture(ctx.doing)
    for c <- [quiet, loud], do: entered(c, 7200)

    assert reasons(ctx.owner) == [{loud.id, "needs_owner"}]
  end
end

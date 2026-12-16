defmodule Slipdock.Overseer.MergeConflictsTest do
  @moduledoc """
  The overseer's `merge_conflicts` watch check (#4949, W-3963 §The conflict
  watch): over the last 14 days on the tree, more than 5% of at least 20
  merge jobs ended in a conflict. It fires naming the rate, the cards and
  W-2738, stays quiet below either threshold, and clears when the rate
  drops.
  """
  use Slipdock.DataCase, async: true

  import Ecto.Query
  import Slipdock.Fixtures

  alias Slipdock.{Boards, Overseer, Repo}
  alias Slipdock.Automations.Alert
  alias Slipdock.Overseer.Watch
  alias Slipdock.Verified.Merging

  @conflict "merge: gh pr merge refused https://github.com/example/app/pull/7: Pull request " <>
              "#7 is not mergeable: the merge commit cannot be cleanly created."
  @moved "merge: https://github.com/example/app/pull/8's head is abc1234, not the accepted " <>
           "commit def5678 (it moved after the card was accepted); nothing merged"

  setup do
    owner = user_fixture("merge-conflicts-owner@example.com")
    board = board_fixture(%{"name" => "Merges", "code" => unique_code()}, owner: owner)
    [_backlog, _todo, _doing, done] = board.columns
    {:ok, settings} = Overseer.put_settings(board, %{"enabled" => true})

    Repo.update_all(from(s in Overseer.Settings, where: s.id == ^settings.id),
      set: [next_run_at: DateTime.add(DateTime.utc_now(), 86_400)]
    )

    now = DateTime.utc_now(:second)
    %{board: board, done: done, now: now, card: merged(done, "Merged fine")}
  end

  defp merged(column, title), do: card_fixture(column, %{"title" => title, "completed" => true})

  # `n` merge jobs on `card`, ended `ago` seconds before `now`.
  defp merges(ctx, card, n, attrs \\ %{}) do
    ago = Map.get(attrs, :ago, 3600)
    attrs = attrs |> Map.delete(:ago) |> Map.put_new(:status, "done")

    for _ <- 1..n//1 do
      working_job_fixture(
        card,
        Map.merge(
          %{kind: "merge", finished_at: DateTime.add(ctx.now, -ago, :second)},
          attrs
        )
      )
    end
  end

  defp conflicts(ctx, card, n, attrs \\ %{}),
    do: merges(ctx, card, n, Map.merge(%{status: "failed", output: @conflict}, attrs))

  defp watch(ctx, now \\ nil) do
    Watch.run(
      Repo.get!(Boards.Board, ctx.board.id),
      Overseer.settings(ctx.board),
      now || ctx.now
    )
  end

  defp fired(result), do: Enum.filter(result.fired, &(&1.check == "merge_conflicts"))
  defp cleared(result), do: Enum.filter(result.cleared, &(&1.check == "merge_conflicts"))

  defp open(ctx),
    do: ctx.board.id |> Watch.open_conditions() |> Enum.filter(&(&1.check == "merge_conflicts"))

  test "it is one of the watch's checks" do
    assert "merge_conflicts" in Watch.check_keys()
    refute Overseer.Checks.MergeConflicts in Watch.always()
  end

  test "2 conflicts in 25 merge jobs over 14 days fires, naming the rate, the cards and W-2738",
       ctx do
    first = merged(ctx.done, "First to clash")
    second = merged(ctx.done, "Second to clash")
    merges(ctx, ctx.card, 23)
    conflicts(ctx, first, 1, %{ago: 7200})
    conflicts(ctx, second, 1, %{ago: 600})

    assert [fired] = fired(watch(ctx))
    assert fired.subject == "tree"
    # The latest card to conflict is the one to open.
    assert fired.card_id == second.id
    assert fired.title =~ "Merge conflicts at 8.0%: 2 of 25 merges in 14 days"
    assert fired.why =~ "8.0%"
    assert fired.why =~ "W-2738"
    assert fired.why =~ "##{first.id} “First to clash”"
    assert fired.why =~ "##{second.id} “Second to clash”"
    refute fired.why =~ "##{ctx.card.id} "
    assert fired.todo =~ "W-2738"

    alert = Repo.get!(Alert, fired.alert_id)
    assert alert.board_id == ctx.board.id
    assert alert.title =~ "Overseer: Merge conflicts at 8.0%"

    # Seen again, it stays quiet.
    assert fired(watch(ctx)) == []
    assert [_] = open(ctx)
  end

  test "under 20 merge jobs it doesn't fire, however many conflict; at 20 it does", ctx do
    merges(ctx, ctx.card, 17)
    conflicts(ctx, merged(ctx.done, "Clash"), 2)

    # 2 of 19: over 10%, but too few merges to say.
    assert fired(watch(ctx)) == []

    merges(ctx, ctx.card, 1)
    assert [fired] = fired(watch(ctx))
    assert fired.title =~ "10.0%: 2 of 20"
  end

  test "at 5% it doesn't fire; just over does", ctx do
    merges(ctx, ctx.card, 38)
    conflicts(ctx, merged(ctx.done, "Clash"), 2)

    # 2 of 40 is exactly 5%.
    assert fired(watch(ctx)) == []

    # 3 of 41 (7.3%).
    conflicts(ctx, merged(ctx.done, "Clash again"), 1)
    assert [fired] = fired(watch(ctx))
    assert fired.title =~ "7.3%: 3 of 41"
  end

  test "only a conflict counts: a moved head, a timeout or another failure doesn't", ctx do
    merges(ctx, ctx.card, 17)
    merges(ctx, ctx.card, 1, %{status: "failed", output: @moved})
    merges(ctx, ctx.card, 1, %{status: "timeout", log_tail: "merge: conflict"})
    merges(ctx, ctx.card, 1, %{status: "failed", output: "merge: gh is not signed in"})

    assert fired(watch(ctx)) == []
  end

  test "cancelled and parked merge jobs aren't counted, nor other kinds", ctx do
    merges(ctx, ctx.card, 10)
    conflicts(ctx, merged(ctx.done, "Clash"), 2)
    merges(ctx, ctx.card, 10, %{status: "cancelled"})
    merges(ctx, ctx.card, 5, %{status: "parked"})
    merges(ctx, ctx.card, 10, %{kind: "verify"})

    # Only 12 merge jobs ended: too few.
    assert fired(watch(ctx)) == []
  end

  test "merge jobs that ended more than 14 days ago are left out", ctx do
    merges(ctx, ctx.card, 23)
    conflicts(ctx, merged(ctx.done, "Old clash"), 2, %{ago: 15 * 86_400})

    # 23 merges in the window, none of them a conflict.
    assert fired(watch(ctx)) == []

    # Just inside the window, they count.
    conflicts(ctx, merged(ctx.done, "Recent clash"), 2, %{ago: 14 * 86_400 - 60})
    assert [fired] = fired(watch(ctx))
    assert fired.title =~ "2 of 25"
    refute fired.why =~ "Old clash"
  end

  test "another tree's merge jobs are left out; a sub-board's count", ctx do
    other = board_fixture(%{"code" => unique_code()})
    [_, _, _, other_done] = other.columns
    conflicts(ctx, merged(other_done, "Elsewhere"), 5)
    merges(ctx, ctx.card, 23)

    assert fired(watch(ctx)) == []

    {:ok, sub} =
      Boards.create_sub_board(ctx.card, hd(Boards.Templates.list_templates(nil)),
        code: unique_code()
      )

    sub_col = hd(Boards.get_board!(sub.id).columns)
    conflicts(ctx, merged(sub_col, "Subcard clash"), 2)

    assert [fired] = fired(watch(ctx))
    assert fired.why =~ "Subcard clash"
    refute fired.why =~ "Elsewhere"
  end

  test "it clears, alert and all, when the rate drops", ctx do
    merges(ctx, ctx.card, 23)
    conflicts(ctx, merged(ctx.done, "Clash"), 2)
    assert [fired] = fired(watch(ctx))
    assert fired.alert_id

    # 2 of 40: 5%, no longer over.
    merges(ctx, ctx.card, 15)

    assert [cleared] = cleared(watch(ctx))
    assert cleared.id == fired.id
    assert open(ctx) == []
    refute Repo.get(Alert, fired.alert_id)
  end

  test "it clears when the conflicts age out of the window", ctx do
    merges(ctx, ctx.card, 23, %{ago: 60})
    conflicts(ctx, merged(ctx.done, "Clash"), 2, %{ago: 13 * 86_400})
    assert [_] = fired(watch(ctx))

    assert [_] = cleared(watch(ctx, DateTime.add(ctx.now, 2 * 86_400, :second)))
  end

  describe "Merging.conflict?/1" do
    test "a failed merge job whose reason is a conflict" do
      assert Merging.conflict?(%{status: "failed", output: @conflict, log_tail: nil})

      assert Merging.conflict?(%{
               status: "failed",
               output: nil,
               log_tail: "merge: gh pr merge refused x: merge conflict between base and head"
             })

      refute Merging.conflict?(%{status: "failed", output: @moved, log_tail: nil})
      refute Merging.conflict?(%{status: "done", output: @conflict, log_tail: nil})
      refute Merging.conflict?(%{status: "failed", output: nil, log_tail: nil})
    end
  end
end

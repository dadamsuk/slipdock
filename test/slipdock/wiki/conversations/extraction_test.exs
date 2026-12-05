defmodule Slipdock.Wiki.Conversations.ExtractionTest do
  @moduledoc """
  Each capture queues one extraction job (#4379, W-3274 part 3): a new or
  changed capture page queues one job in the Knowledge Base's `memory`
  runner pool, kind `memory`, its prompt the page's code; the same text
  again queues none; a capture while the page's job is still unclaimed
  queues nothing more, and one after the claim queues a new one. A queued
  job whose page has gone or been archived is withdrawn before the pool's
  next claim.
  """
  use Slipdock.DataCase, async: true

  import Ecto.Query
  import Slipdock.Fixtures

  alias Slipdock.{Repo, Runners, Wiki}
  alias Slipdock.Runners.Job
  alias Slipdock.Wiki.{Conversations, KnowledgeBase}
  alias Slipdock.Wiki.Conversations.Extraction

  @session "5f0c2a7e-91d4-4c3b-8a21-7d6e5b4c3a21"

  setup do
    user = user_fixture()
    {:ok, kb} = KnowledgeBase.ensure(user)
    %{user: user, kb: kb}
  end

  defp capture(ctx, text, session \\ @session) do
    attrs = %{"source" => "chat", "session_id" => session, "transcript" => text}
    {:ok, capture} = Conversations.capture(ctx.user, ctx.kb, attrs)
    capture
  end

  defp jobs(ctx),
    do: Repo.all(from(j in Job, where: j.root_board_id == ^ctx.kb.id, order_by: [asc: j.id]))

  defp runner(ctx, pool \\ "memory") do
    {:ok, runner, _} =
      Runners.create_runner(ctx.kb, %{"name" => "memory-box", "pool" => pool}, ctx.user)

    runner
  end

  test "a new capture queues one memory job on the Knowledge Base carrying the page code", ctx do
    %{page: page, status: :created, job: %Job{} = job} = capture(ctx, "We chose three retries.")

    assert [only] = jobs(ctx)
    assert only.id == job.id

    assert %Job{
             pool: "memory",
             kind: "memory",
             prompt: prompt,
             status: "queued",
             card_id: nil,
             board_id: board_id
           } = only

    assert prompt == page.code
    assert board_id == ctx.kb.id
    assert Extraction.pool() == "memory"
  end

  test "the same text again queues nothing", ctx do
    capture(ctx, "We chose three retries.")
    assert %{status: :unchanged, job: nil} = capture(ctx, "We chose three retries.")
    assert length(jobs(ctx)) == 1
  end

  test "a changed capture while the job is unclaimed queues nothing more", ctx do
    %{job: first} = capture(ctx, "We chose three retries.")

    assert %{status: :updated, job: again} = capture(ctx, "We chose four retries.")
    assert again.id == first.id
    assert [%Job{status: "queued"}] = jobs(ctx)
  end

  test "after the claim, a changed capture queues a new one, and only one", ctx do
    %{page: page, job: first} = capture(ctx, "We chose three retries.")

    claimed = Runners.claim(runner(ctx))
    assert claimed.id == first.id
    assert claimed.prompt == page.code
    assert Runners.claimed_prompt(claimed) == page.code

    assert %{status: :updated, job: second} = capture(ctx, "We chose four retries.")
    assert second.id != first.id
    assert %{status: :updated, job: ^second} = capture(ctx, "We chose five retries.")

    assert [%Job{status: "claimed"}, %Job{status: "queued", prompt: code}] = jobs(ctx)
    assert code == page.code
  end

  test "an unchanged capture after the claim queues none", ctx do
    capture(ctx, "We chose three retries.")
    Runners.claim(runner(ctx))

    assert %{status: :unchanged, job: nil} = capture(ctx, "We chose three retries.")
    assert length(jobs(ctx)) == 1
  end

  test "each session's page has its own job", ctx do
    %{job: one} = capture(ctx, "We chose three retries.")
    %{job: two} = capture(ctx, "We chose blue.", "another-session")

    assert one.id != two.id
    assert length(jobs(ctx)) == 2
  end

  test "only the memory pool's runners are handed it", ctx do
    capture(ctx, "We chose three retries.")
    assert Runners.claim(runner(ctx, "default")) == nil
  end

  test "a held-back queue leaves the capture made and no job", ctx do
    # The tree's open jobs at their cap: the queue refuses, the capture stands.
    # The fillers' prompts are never a page code: one that matched the
    # capture's own code would be taken as its job already queued (#4489).
    max = Runners.limits().max_open_per_tree
    now = DateTime.utc_now(:second)

    Repo.insert_all(
      Job,
      for n <- 1..max do
        %{
          board_id: ctx.kb.id,
          root_board_id: ctx.kb.id,
          pool: "memory",
          kind: "memory",
          prompt: "held-#{n}",
          status: "queued",
          inserted_at: now,
          updated_at: now
        }
      end
    )

    assert %{status: :created, job: nil, page: page} = capture(ctx, "We chose three retries.")
    assert Wiki.get_page!(page.id)
  end

  describe "a queued job whose page is gone" do
    test "is withdrawn at the next claim when the page was archived", ctx do
      %{page: page, job: job} = capture(ctx, "We chose three retries.")
      {:ok, _} = Wiki.archive_page(Wiki.get_page!(page.id))

      assert Runners.claim(runner(ctx)) == nil

      assert %Job{status: "cancelled", error: error} = Repo.get!(Job, job.id)
      assert error =~ page.code
    end

    test "is withdrawn at the next claim when the page was deleted", ctx do
      %{page: page, job: job} = capture(ctx, "We chose three retries.")
      %{job: other} = capture(ctx, "We chose blue.", "another-session")
      {:ok, _} = Wiki.delete_page(Wiki.get_page!(page.id))

      # The one whose page is still there is the one handed out.
      assert Runners.claim(runner(ctx)).id == other.id
      assert Repo.get!(Job, job.id).status == "cancelled"
    end

    test "a runner of another pool withdraws nothing", ctx do
      %{page: page, job: job} = capture(ctx, "We chose three retries.")
      {:ok, _} = Wiki.archive_page(Wiki.get_page!(page.id))

      assert Extraction.withdraw_gone(runner(ctx, "default")) == 0
      assert Repo.get!(Job, job.id).status == "queued"
    end
  end
end

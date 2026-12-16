defmodule SlipdockWeb.WorldLiveTest do
  @moduledoc """
  The At a glance page (#4733, `/world`): the numbers, the urgency bands,
  a machine with its load and the card its runner is building, the queue
  and the board bars; each working job's live log, folded until revealed
  (#4938); an empty world says so; and nobody signed out gets in.
  """
  use SlipdockWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Slipdock.Fixtures

  alias Slipdock.{Machines, Repo, Runners}
  alias Slipdock.Runners.{MachineRunners, Transcript}
  alias SlipdockWeb.BoardLive.JobLogComponent

  @line ~s({"type":"assistant","timestamp":"2026-12-16T09:00:00Z","message":{"content":[{"type":"text","text":"Reading the card first."}]}}\n)
  @more ~s({"type":"assistant","timestamp":"2026-12-16T09:00:05Z","message":{"content":[{"type":"text","text":"Running the tests now."}]}}\n)

  test "a world with work and a machine building", %{conn: conn} do
    user = user_fixture()
    board = board_fixture(%{"name" => "Keystone"}, owner: user)
    todo = Enum.find(board.columns, &(&1.category == "todo"))
    doing = Enum.find(board.columns, &(&1.category == "doing"))

    late =
      card_fixture(todo, %{
        "title" => "Renew the domain",
        "due_date" => Date.add(Date.utc_today(), -2)
      })

    building = card_fixture(doing, %{"title" => "Build the page"})

    {:ok, key, _} = Machines.create_enrolment_key(user, [board.id])

    {:ok, {_, m}} =
      Machines.enrol_with_key(key, %{
        "hostname" => "build-box",
        "os" => "linux",
        "arch" => "amd64"
      })

    Machines.Vitals.record(m, %{
      "load1" => "6",
      "cpus" => "8",
      "mem_total_mb" => "4000",
      "mem_available_mb" => "1000"
    })

    {:ok, r} =
      MachineRunners.add_runner(m, board, %{
        "pool" => "dev",
        "config" => %{"directory" => "/srv/src/a/b/keystone"}
      })

    Repo.update!(Ecto.Changeset.change(r, last_seen_at: DateTime.utc_now(:second)))
    working_job_fixture(building, %{runner_id: r.id, pool: "dev", step: "Running the tests"})
    working_job_fixture(card_fixture(todo, %{"title" => "Next in line"}), %{status: "queued"})

    {:ok, view, html} = conn |> log_in_user(user) |> live(~p"/world")

    assert html =~ "At a glance"
    assert view |> element("#world-stat-overdue") |> render() =~ ">1<"
    assert view |> element("#world-stat-runners") |> render() =~ "1/1"
    assert has_element?(view, "#world-band-overdue #world-card-#{late.id}")
    assert has_element?(view, "#world-band-doing #world-card-#{building.id}")

    machine = view |> element("#world-machine-#{m.id}") |> render()
    assert machine =~ "75%"
    assert machine =~ "load 6.0 on 8 CPUs"
    assert machine =~ "mem 75%"
    assert machine =~ "Build the page"
    assert machine =~ "Running the tests"
    assert machine =~ "…/b/keystone"

    assert view |> element("#world-queue") |> render() =~ "Next in line"
    assert has_element?(view, "#world-board-#{board.id}")

    # It reads itself again on its tick.
    send(view.pid, :tick)
    assert render(view) =~ "Renew the domain"
  end

  describe "a working job's live log (#4938)" do
    setup %{conn: conn} do
      user = user_fixture()
      board = board_fixture(%{"name" => "Logs"}, owner: user)
      card = card_fixture(hd(board.columns), %{"title" => "Watch me"})
      {:ok, runner, _} = Runners.create_runner(board, %{"name" => "laptop", "pool" => "dev"})
      {:ok, job} = Runners.queue(card, %{pool: "dev", kind: "claude", prompt: "go"})
      Runners.claim(runner)
      %{conn: log_in_user(conn, user), board: board, runner: runner, job: job}
    end

    test "is folded under its runner until revealed, then follows the runner live", ctx do
      {:ok, 1} = Transcript.append(ctx.runner, ctx.job.id, 0, @line)
      {:ok, view, _} = live(ctx.conn, ~p"/world")
      id = JobLogComponent.id("world", ctx.job.id)

      # Offered under the runner's row, folded: nothing of it is on the page.
      assert has_element?(view, "#world-runner-#{ctx.runner.id} ##{id}-toggle", "1 line")
      assert has_element?(view, "##{id}-toggle[aria-expanded=false]", "updating")
      refute has_element?(view, "##{id}-lines")
      refute render(view) =~ "Reading the card first."

      # Revealed: the lines so far, then each new one as the runner sends it.
      view |> element("##{id}-toggle") |> render_click()
      assert view |> element("##{id}-lines") |> render() =~ "Reading the card first."

      {:ok, 2} = Transcript.append(ctx.runner, ctx.job.id, 1, @more)
      render(view)
      assert view |> element("##{id}-lines") |> render() =~ "Running the tests now."

      # The page's own refresh leaves it open, and reads no line twice.
      send(view.pid, :tick)
      html = view |> element("##{id}-lines") |> render()
      assert length(String.split(html, "Reading the card first.")) == 2

      # And it folds again on its own.
      view |> element("##{id}-toggle") |> render_click()
      refute has_element?(view, "##{id}-lines")
    end

    test "a folded log keeps its count as lines arrive, and each opens on its own", ctx do
      card2 = card_fixture(hd(ctx.board.columns), %{"title" => "And me"})
      {:ok, other, _} = Runners.create_runner(ctx.board, %{"name" => "desk", "pool" => "ops"})
      {:ok, job2} = Runners.queue(card2, %{pool: "ops", kind: "claude", prompt: "go"})
      Runners.claim(other)

      {:ok, view, _} = live(ctx.conn, ~p"/world")
      id = JobLogComponent.id("world", ctx.job.id)
      id2 = JobLogComponent.id("world", job2.id)

      {:ok, 1} = Transcript.append(ctx.runner, ctx.job.id, 0, @line)
      render(view)
      assert has_element?(view, "##{id}-toggle", "1 line")
      refute has_element?(view, "##{id}-lines")

      view |> element("##{id2}-toggle") |> render_click()
      assert has_element?(view, "##{id2}-empty", "about once a minute")
      refute has_element?(view, "##{id}-lines")
    end
  end

  test "an empty world says nothing is pressing and offers to add a machine", %{conn: conn} do
    {:ok, view, _html} =
      conn
      |> log_in_user(user_fixture("empty-#{System.unique_integer([:positive])}@example.com"))
      |> live(~p"/world")

    assert has_element?(view, "#world-todo-empty")
    assert has_element?(view, "#world-no-machines a[href='/account/machines']")
    refute has_element?(view, "#world-queue")
  end

  test "signed out, it asks for a sign-in" do
    assert {:error, {:redirect, %{to: to}}} = live(build_conn(), ~p"/world")
    assert to =~ "/login"
  end
end

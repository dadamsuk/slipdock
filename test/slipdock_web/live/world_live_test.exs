defmodule SlipdockWeb.WorldLiveTest do
  @moduledoc """
  The At a glance page (#4733, `/world`): the numbers, the urgency bands,
  a machine with its load and the card its runner is building, the queue
  and the board bars; an empty world says so; and nobody signed out gets in.
  """
  use SlipdockWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Slipdock.Fixtures

  alias Slipdock.{Machines, Repo}
  alias Slipdock.Runners.MachineRunners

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

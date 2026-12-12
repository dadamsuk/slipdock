defmodule Slipdock.MachineVitalsTest do
  @moduledoc """
  How loaded a machine is (#4733, `Slipdock.Machines.Vitals`): what the
  daemon sends with its config ask is checked, kept on the machine and
  read back as a summary; anything out of range is dropped, and an ask with
  none leaves the machine as it was.
  """
  use Slipdock.DataCase, async: true

  import Slipdock.Fixtures

  alias Slipdock.{Machines, Repo}
  alias Slipdock.Machines.{Machine, Vitals}

  @now ~U[2026-12-12 12:00:00Z]

  setup do
    user = user_fixture()
    board = board_fixture(%{"name" => "Served"}, owner: user)
    {:ok, key, _} = Machines.create_enrolment_key(user, [board.id])

    {:ok, {_, machine}} =
      Machines.enrol_with_key(key, %{"hostname" => "box", "os" => "linux", "arch" => "amd64"})

    %{machine: machine}
  end

  test "parse keeps the numbers in range and drops the rest" do
    assert Vitals.parse(%{
             "load1" => "1.257",
             "load5" => "0.5",
             "load15" => "-1",
             "cpus" => "8",
             "mem_total_mb" => "16000",
             "mem_available_mb" => "4000",
             "version" => "3"
           }) == %{
             "load1" => 1.26,
             "load5" => 0.5,
             "cpus" => 8,
             "mem_total_mb" => 16000,
             "mem_available_mb" => 4000
           }

    assert Vitals.parse(%{"load1" => "lots", "cpus" => "0", "mem_total_mb" => "x"}) == %{}
    assert Vitals.parse(%{"load1" => "99999", "cpus" => "1.5"}) == %{}
    # More memory free than there is says nothing about memory.
    assert Vitals.parse(%{"mem_total_mb" => "10", "mem_available_mb" => "20", "cpus" => "2"}) ==
             %{"cpus" => 2}

    assert Vitals.parse(nil) == %{}
  end

  test "record keeps them with the time, and an ask with none leaves them", ctx do
    at = DateTime.truncate(@now, :second)
    assert :ok = Vitals.record(ctx.machine, %{"load1" => "2", "cpus" => "4"}, at)
    m = Repo.get!(Machine, ctx.machine.id)
    assert m.vitals == %{"load1" => 2.0, "cpus" => 4}
    assert m.vitals_at == at

    assert :none = Vitals.record(ctx.machine, %{"version" => "1", "wait" => "25"})
    assert Repo.get!(Machine, ctx.machine.id).vitals == %{"load1" => 2.0, "cpus" => 4}
  end

  test "summary: load over CPUs and memory in use, nil when stale or missing", ctx do
    m = %{
      ctx.machine
      | vitals: %{"load1" => 12.0, "cpus" => 8, "mem_total_mb" => 2000, "mem_available_mb" => 500},
        vitals_at: @now
    }

    assert Vitals.summary(m, @now) == %{
             load: 12.0,
             cpus: 8,
             load_pct: 150,
             mem_pct: 75,
             mem_total_mb: 2000
           }

    assert Vitals.summary(m, DateTime.add(@now, 181)) == nil

    assert Vitals.summary(%{m | vitals: %{"cpus" => 8}}, @now) == %{
             load: nil,
             cpus: 8,
             load_pct: nil,
             mem_pct: nil,
             mem_total_mb: nil
           }

    assert Vitals.summary(%{m | vitals: nil}, @now) == nil
  end
end

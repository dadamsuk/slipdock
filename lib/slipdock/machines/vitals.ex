defmodule Slipdock.Machines.Vitals do
  @moduledoc """
  How loaded a machine is (#4733): what its daemon sends with each config
  ask (`GET /api/machine/config`, every half minute or so), kept on the
  machine as `vitals` with `vitals_at`. The At a glance page
  (`SlipdockWeb.WorldLive.Index`) draws it as a gauge; nothing acts on it.

  The daemon sends any of these query parameters, each a plain number:

    * `load1`, `load5`, `load15` — the load average (0 to 10 000);
    * `cpus` — how many CPUs the machine has (1 to 4096);
    * `mem_total_mb`, `mem_available_mb` — memory in MiB (up to 64 TiB),
      available no more than total.

  A value that isn't a number in range is dropped, and the rest kept; with
  none left nothing is written, so an older daemon that sends none leaves
  the machine as it was.
  """
  import Ecto.Query

  alias Slipdock.Machines.Machine
  alias Slipdock.Repo

  @floats [{"load1", 10_000}, {"load5", 10_000}, {"load15", 10_000}]
  @ints [
    {"cpus", 4096},
    {"mem_total_mb", 64 * 1024 * 1024},
    {"mem_available_mb", 64 * 1024 * 1024}
  ]

  # Older than this, the reading says nothing about now.
  @fresh_seconds 180

  @doc "The vitals in `params` that pass, as a map with string keys (maybe empty)."
  def parse(params) when is_map(params) do
    floats =
      for {key, max} <- @floats, v = float(params[key], max), v != nil, into: %{}, do: {key, v}

    ints = for {key, max} <- @ints, v = int(params[key], max), v != nil, into: %{}, do: {key, v}
    vitals = floats |> Map.merge(ints) |> Map.reject(fn {k, v} -> k == "cpus" and v == 0 end)

    case vitals do
      %{"mem_total_mb" => total, "mem_available_mb" => free} when free > total ->
        Map.drop(vitals, ["mem_total_mb", "mem_available_mb"])

      _ ->
        vitals
    end
  end

  def parse(_), do: %{}

  @doc """
  Records the vitals in `params` on `machine`. Returns `:ok`, or `:none` when
  there were none to record.
  """
  def record(%Machine{id: id}, params, now \\ DateTime.utc_now(:second)) do
    case parse(params) do
      empty when empty == %{} ->
        :none

      vitals ->
        Repo.update_all(from(m in Machine, where: m.id == ^id),
          set: [vitals: vitals, vitals_at: now]
        )

        :ok
    end
  end

  @doc """
  A machine's vitals for display, or nil when it has none or they are stale:
  `%{load: load1 or nil, cpus:, load_pct: load1 over CPUs as a percentage
  (may pass 100), mem_pct: memory in use as a percentage, mem_total_mb:}`.
  """
  def summary(machine, now \\ DateTime.utc_now())

  def summary(%Machine{vitals: v, vitals_at: %DateTime{} = at}, now)
      when is_map(v) and v != %{} do
    if DateTime.diff(now, at) <= @fresh_seconds do
      load = v["load1"]
      cpus = v["cpus"]
      total = v["mem_total_mb"]
      free = v["mem_available_mb"]

      %{
        load: load,
        cpus: cpus,
        load_pct:
          if(is_number(load) and is_integer(cpus) and cpus > 0, do: round(load / cpus * 100)),
        mem_pct:
          if(is_integer(total) and total > 0 and is_integer(free),
            do: round((total - free) / total * 100)
          ),
        mem_total_mb: total
      }
    end
  end

  def summary(_machine, _now), do: nil

  defp float(v, max) when is_binary(v) do
    case Float.parse(v) do
      {f, ""} -> float(f, max)
      _ -> nil
    end
  end

  defp float(v, max) when is_number(v) and v >= 0 and v <= max, do: Float.round(v * 1.0, 2)
  defp float(_, _), do: nil

  defp int(v, max) when is_binary(v) do
    case Integer.parse(v) do
      {i, ""} -> int(i, max)
      _ -> nil
    end
  end

  defp int(v, max) when is_integer(v) and v >= 0 and v <= max, do: v
  defp int(_, _), do: nil
end

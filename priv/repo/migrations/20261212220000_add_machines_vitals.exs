defmodule Slipdock.Repo.Migrations.AddMachinesVitals do
  use Ecto.Migration

  # How loaded a machine is (#4733): what its daemon reported with its last
  # config ask (load average, CPU count, memory), and when.
  def change do
    alter table(:machines) do
      add :vitals, :map
      add :vitals_at, :utc_datetime
    end
  end
end

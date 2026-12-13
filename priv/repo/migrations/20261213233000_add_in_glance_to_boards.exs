defmodule Slipdock.Repo.Migrations.AddInGlanceToBoards do
  use Ecto.Migration

  # Whether the board shows on the At a glance page (#4754). On for every
  # board until someone who can change its settings turns it off.
  def change do
    alter table(:boards) do
      add :in_glance, :boolean, null: false, default: true
    end
  end
end

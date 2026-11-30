defmodule Slipdock.Repo.Migrations.AddCardsReleaseWhenDone do
  use Ecto.Migration

  # #4182: a card whose merge asks for a release on a batched tree.
  def change do
    alter table(:cards) do
      add :release_when_done, :boolean, null: false, default: false
    end
  end
end

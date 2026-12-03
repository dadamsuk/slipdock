defmodule Slipdock.Repo.Migrations.AddBoardsWaitingUnowned do
  use Ecto.Migration

  # #4373: Waiting on you's "In progress with nobody on it" check, a setting
  # of the top board's, off by default for every board, existing ones too.
  def change do
    alter table(:boards) do
      add :waiting_unowned, :boolean, null: false, default: false
    end
  end
end

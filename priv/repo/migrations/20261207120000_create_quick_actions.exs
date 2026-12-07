defmodule Slipdock.Repo.Migrations.CreateQuickActions do
  use Ecto.Migration

  # Quick actions (#4526): buttons on a card, defined in the board's
  # settings. Each is a label, the sentence its owner wrote (`source`) and
  # what the model made of it (`spec`: conditions and actions, as a rule's),
  # the lists whose cards show it (`column_ids`, empty for every list) and
  # whether clicking it closes the card afterwards.
  def change do
    create table(:quick_actions) do
      add :board_id, references(:boards, on_delete: :delete_all), null: false
      add :created_by_id, references(:users, on_delete: :nilify_all)
      add :label, :string, null: false
      add :source, :text, null: false
      add :spec, :map, null: false
      add :column_ids, {:array, :integer}, null: false, default: []
      add :close_after, :boolean, null: false, default: false
      add :position, :integer, null: false, default: 0

      timestamps(type: :utc_datetime)
    end

    create index(:quick_actions, [:board_id, :position])
    create index(:quick_actions, [:created_by_id])
  end
end

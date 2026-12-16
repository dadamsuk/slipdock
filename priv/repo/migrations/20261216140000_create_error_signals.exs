defmodule Slipdock.Repo.Migrations.CreateErrorSignals do
  use Ecto.Migration

  # Error signals (#4940, spec W-3962, `Slipdock.Signals`): a tracker's
  # error groups, one row per tree and fingerprint, each pointing at the
  # card that holds it now (a returning error moves it to a new card).
  # `error_signal_drops` counts what the hourly cap turned away, an hour a
  # row. And the switch on the tree's root, off for every board.
  def change do
    create table(:error_signals) do
      add :root_board_id, references(:boards, on_delete: :delete_all), null: false
      add :fingerprint, :string, size: 200, null: false
      add :card_id, references(:cards, on_delete: :nilify_all)
      add :title, :string, size: 200, null: false
      add :count, :integer, null: false, default: 1
      add :first_seen_at, :utc_datetime_usec, null: false
      add :last_seen_at, :utc_datetime_usec, null: false
      # When `card_id` was filed: what the hourly cap counts.
      add :filed_at, :utc_datetime_usec
      # Repeats not yet said on the card, and the day they were last said.
      add :unsaid, :integer, null: false, default: 0
      add :said_on, :date

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:error_signals, [:root_board_id, :fingerprint])
    create index(:error_signals, [:root_board_id, :filed_at])
    create index(:error_signals, [:card_id])

    create table(:error_signal_drops) do
      add :root_board_id, references(:boards, on_delete: :delete_all), null: false
      add :hour, :utc_datetime, null: false
      add :count, :integer, null: false, default: 0
      add :alert_id, references(:alerts, on_delete: :nilify_all)

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:error_signal_drops, [:root_board_id, :hour])
    create index(:error_signal_drops, [:alert_id])

    alter table(:boards) do
      add :error_signals, :boolean, null: false, default: false
    end
  end
end

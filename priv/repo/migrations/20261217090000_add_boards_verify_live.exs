defmodule Slipdock.Repo.Migrations.AddBoardsVerifyLive do
  use Ecto.Migration

  # The live check: a verifier runs the built app against the real services
  # the change calls, and says for each what it saw. Off: no board's verify
  # prompt or verdicts change.
  def change do
    alter table(:boards) do
      add :verify_live, :boolean, null: false, default: false
    end
  end
end

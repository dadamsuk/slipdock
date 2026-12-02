defmodule Slipdock.Repo.Migrations.DropBoardLaneColumns do
  @moduledoc """
  Lanes off, the columns (#3194): #3178 took `lanes`, `lane_mode` and
  `shared_paths` out of `Slipdock.Boards.Board` and left the columns, so the
  release before it never read a missing one during the deploy. That
  release is out, so they go. A rollback puts them back at their defaults.
  """
  use Ecto.Migration

  def change do
    alter table(:boards) do
      remove :lanes, :boolean, default: false, null: false
      remove :lane_mode, :string, default: "off", null: false
      remove :shared_paths, {:array, :string}, default: [], null: false
    end
  end
end

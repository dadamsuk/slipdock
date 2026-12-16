defmodule Slipdock.Repo.Migrations.AddBoardsReviewLimit do
  use Ecto.Migration

  # #4947: hold new automated work while this many items on the tree wait on
  # a person. A setting of the root board's; 0, the default, is off.
  def change do
    alter table(:boards) do
      add :review_limit, :integer, null: false, default: 0
    end
  end
end

defmodule Slipdock.Repo.Migrations.AddBoardsRejectionTrip do
  use Ecto.Migration

  # #4948: pause the tree's runners when N of the last M verify verdicts
  # are rejections. Settings of the root board's; a trip of 0, the default,
  # is off, and the window is 10 verdicts unless set.
  def change do
    alter table(:boards) do
      add :rejection_trip, :integer, null: false, default: 0
      add :rejection_window, :integer, null: false, default: 10
    end
  end
end

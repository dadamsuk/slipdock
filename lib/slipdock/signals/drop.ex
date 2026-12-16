defmodule Slipdock.Signals.Drop do
  @moduledoc """
  The signals the hourly cap turned away on a tree (#4940), an hour a row,
  and the alert that says so (`Slipdock.Signals`).
  """
  use Ecto.Schema

  schema "error_signal_drops" do
    field :hour, :utc_datetime
    field :count, :integer, default: 0

    belongs_to :root_board, Slipdock.Boards.Board
    belongs_to :alert, Slipdock.Automations.Alert

    timestamps(type: :utc_datetime_usec)
  end
end

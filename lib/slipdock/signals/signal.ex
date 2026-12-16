defmodule Slipdock.Signals.Signal do
  @moduledoc """
  One error group a tracker reported for a tree (#4940, spec W-3962),
  keyed by the tree's root and the tracker's `fingerprint`. Written only by
  `Slipdock.Signals`.

    * `card_id` — the card that holds it now; a returning error moves it to
      the new card, and the old one is named on it;
    * `count` — every signal seen for it, across its cards;
    * `filed_at` — when its card was filed, which the hourly cap counts;
    * `unsaid` / `said_on` — repeats not yet said on the card, and the day
      they last were: a card hears about repeats at most once a day.
  """
  use Ecto.Schema

  schema "error_signals" do
    field :fingerprint, :string
    field :title, :string
    field :count, :integer, default: 1
    field :first_seen_at, :utc_datetime_usec
    field :last_seen_at, :utc_datetime_usec
    field :filed_at, :utc_datetime_usec
    field :unsaid, :integer, default: 0
    field :said_on, :date

    belongs_to :root_board, Slipdock.Boards.Board
    belongs_to :card, Slipdock.Boards.Card

    timestamps(type: :utc_datetime_usec)
  end
end

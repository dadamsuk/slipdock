defmodule Slipdock.QuickActions.QuickAction do
  @moduledoc """
  One quick action (#4526): a button on the cards of a board, defined in
  its settings. `label` is what the button says; `source` is the sentence
  its owner wrote and `spec` what the model made of it (conditions and
  actions, checked by `Slipdock.Automations.Spec.validate_button/1`).

  `column_ids` are the lists whose cards show the button, empty for every
  list; `close_after` closes the card once the button has run.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias Slipdock.Automations.Spec

  @max_label 40

  schema "quick_actions" do
    field :label, :string
    field :source, :string
    field :spec, :map
    field :column_ids, {:array, :integer}, default: []
    field :close_after, :boolean, default: false
    field :position, :integer, default: 0

    belongs_to :board, Slipdock.Boards.Board
    belongs_to :created_by, Slipdock.Accounts.User

    timestamps(type: :utc_datetime)
  end

  @doc "How long a button's label may be."
  def max_label, do: @max_label

  def changeset(action, attrs) do
    action
    |> cast(attrs, [:label, :source, :spec, :column_ids, :close_after])
    |> update_change(:label, &String.trim/1)
    |> update_change(:source, &String.trim/1)
    |> validate_required([:label, :source, :spec, :board_id],
      message: "can't be blank"
    )
    |> validate_length(:label, max: @max_label)
    |> validate_length(:source, max: 2000)
    |> validate_spec()
  end

  @doc "Whether the button shows on a card in the list `column_id`."
  def applies_to?(%__MODULE__{column_ids: ids}, _column_id) when ids in [nil, []], do: true
  def applies_to?(%__MODULE__{column_ids: ids}, column_id), do: Enum.member?(ids, column_id)

  @doc "What the button does, in words, for the settings list."
  def summary(%__MODULE__{spec: spec}), do: Spec.button_summary(spec)

  defp validate_spec(changeset) do
    case get_change(changeset, :spec) do
      nil ->
        changeset

      spec ->
        case Spec.validate_button(spec) do
          {:ok, normalised} -> put_change(changeset, :spec, normalised)
          {:error, message} -> add_error(changeset, :spec, message)
        end
    end
  end
end

defmodule Slipdock.QuickActions do
  @moduledoc """
  Quick actions (#4526): buttons on the top line of an open card, defined
  in the board's settings.

  Each is written as a sentence ("Move to Done if not assigned"), turned
  once into conditions and actions by the model
  (`Slipdock.Automations.Parser.parse_button/3`), and run by the
  automations' own runner (`Slipdock.Automations.Runner`) when somebody
  clicks it: no trigger, no schedule, no confirmation. So the vocabulary is
  the automations' own, less the `runner` action (a runner job belongs to a
  rule, and a button isn't one).

  Defining buttons is the board owner's (`:edit_quick_action`); running one
  needs write on the card (`:run_quick_action`). Once the person is let
  through, the actions run as the board's own, as a rule's do, named after
  the button in the activity.
  """

  import Ecto.Query, warn: false

  alias Slipdock.{Automations, ChangesetErrors, Policy, Repo}
  alias Slipdock.Accounts.User
  alias Slipdock.Automations.{Parser, Rule, Runner, Spec}
  alias Slipdock.Boards.{Board, Card}
  alias Slipdock.QuickActions.QuickAction

  @max_actions 20

  @doc "How many quick actions one board may have."
  def max_actions, do: @max_actions

  @doc "The board's quick actions, in the order they show."
  def list(board_id) when is_integer(board_id) do
    from(q in QuickAction,
      where: q.board_id == ^board_id,
      order_by: [asc: q.position, asc: q.id]
    )
    |> Repo.all()
  end

  @doc "The buttons `card` shows: its board's, for the list it is in."
  def for_card(%Card{board_id: board_id, column_id: column_id}) when is_integer(board_id) do
    board_id |> list() |> Enum.filter(&QuickAction.applies_to?(&1, column_id))
  end

  def for_card(_), do: []

  @doc """
  The quick action `id` if it is on `board_id`, else nil. For ids that come
  from a client.
  """
  def get(board_id, id) do
    case Integer.parse(to_string(id)) do
      {id, ""} ->
        Repo.one(from(q in QuickAction, where: q.board_id == ^board_id and q.id == ^id))

      _ ->
        nil
    end
  end

  @doc """
  The quick action on `board_id` that `ref` names: its id, or its label
  (any case). For the API, CLI and MCP (#4527), where a person names a
  button by what it says.
  """
  def find(board_id, ref) do
    ref = ref |> to_string() |> String.trim()

    get(board_id, ref) ||
      Enum.find(list(board_id), &(String.downcase(&1.label) == String.downcase(ref)))
  end

  @doc """
  The ids of the lists on `board` that `refs` name, each by id or name (any
  case), in order: `{:ok, ids}`, or `{:error, message}` naming the first it
  hasn't got. `nil` is every list, as `[]` is. For the API (#4527), where
  lists are named.
  """
  def column_ids(%Board{} = board, refs) do
    columns = board(board.id).columns

    refs
    |> List.wrap()
    |> Enum.reduce_while({:ok, []}, fn ref, {:ok, acc} ->
      case find_column(columns, ref) do
        nil -> {:halt, {:error, "this board has no list “#{ref}”"}}
        column -> {:cont, {:ok, acc ++ [column.id]}}
      end
    end)
  end

  defp find_column(columns, ref) do
    text = ref |> to_string() |> String.trim()

    Enum.find(columns, &(to_string(&1.id) == text)) ||
      Enum.find(columns, &(String.downcase(&1.name) == String.downcase(text)))
  end

  @doc """
  Adds a quick action to `board` from `attrs` ("label", "source",
  "column_ids", "close_after"), asking the model of `opts[:created_by]`
  (required) to turn the source into actions; or from an exact "spec"
  (conditions and actions, no model), whose source defaults to what it does
  in words. Returns `{:ok, action}` or
  `{:error, message}`.
  """
  def create(%Board{} = board, attrs, opts \\ []) do
    board = board(board.id)

    with :ok <- Policy.authorize(:edit_quick_action, board),
         :ok <- check_count(board),
         {:ok, attrs} <- prepare(board, attrs, nil, opts) do
      %QuickAction{
        board_id: board.id,
        created_by_id: opts[:created_by] && opts[:created_by].id,
        position: next_position(board.id)
      }
      |> QuickAction.changeset(attrs)
      |> check_recipients(board)
      |> Repo.insert()
      |> result()
      |> tap_ok(&log(&1, "added quick action “#{&1.label}”"))
    end
  end

  @doc """
  Changes a quick action. The source is only read again by the model when
  it has changed, so renaming a button or changing its lists costs no call.
  """
  def update(%QuickAction{} = action, attrs, opts \\ []) do
    board = board(action.board_id)

    with :ok <- Policy.authorize(:edit_quick_action, board),
         {:ok, attrs} <- prepare(board, attrs, action, opts) do
      action
      |> QuickAction.changeset(attrs)
      |> check_recipients(board)
      |> Repo.update()
      |> result()
    end
  end

  @doc "Removes a quick action."
  def delete(%QuickAction{} = action) do
    with :ok <- Policy.authorize(:edit_quick_action, %Board{id: action.board_id}),
         {:ok, deleted} <- Repo.delete(action) do
      log(deleted, "removed quick action “#{deleted.label}”")
      {:ok, deleted}
    end
  end

  @doc """
  Runs the quick action on `card`, as somebody who can write it. Returns
  `{:ok, results}` (one `{:ok, label}` or `{:error, reason}` per action),
  `{:skipped, conditions}` when the card doesn't meet the button's
  conditions, or `{:error, message}` when the button isn't the card's or
  the person may not change it.
  """
  def run(%QuickAction{} = action, %Card{} = card) do
    card = Repo.get(Card, card.id)

    cond do
      is_nil(card) ->
        {:error, "That card has gone."}

      card.board_id != action.board_id or not QuickAction.applies_to?(action, card.column_id) ->
        {:error, "“#{action.label}” isn't one of this card's quick actions."}

      true ->
        with :ok <- Policy.authorize(:run_quick_action, card), do: run_now(action, card)
    end
  end

  defp run_now(action, card) do
    if Runner.conditions_match?(Spec.conditions(action.spec), Runner.decorate(card)) do
      {:ok, fire(action, card)}
    else
      {:skipped, Spec.conditions(action.spec)}
    end
  end

  # As `Slipdock.Automations` fires a rule: one level deeper, named after the
  # button, so the writes are the board's own and say who made them, and a
  # rule they set off still stops at the automations' depth.
  defp fire(action, card) do
    rule = %Rule{
      id: nil,
      name: action.label,
      board_id: action.board_id,
      spec: Map.put(action.spec, "trigger", %{"type" => "quick_action"}),
      scope: "board"
    }

    previous = Process.get(:automation_depth, 0)
    Process.put(:automation_depth, previous + 1)

    try do
      Slipdock.Actor.as_rule("Quick action “#{action.label}”", fn ->
        Runner.run(rule, %{type: "quick_action", card: card, board_id: card.board_id})
      end)
    rescue
      exception -> [{:error, Exception.message(exception)}]
    after
      Process.put(:automation_depth, previous)
    end
  end

  ## Helpers ------------------------------------------------------------------

  # The attrs as the changeset takes them: the lists kept to the board's
  # own, the checkbox as a boolean, and the spec from the model when the
  # source is new or changed.
  defp prepare(board, attrs, existing, opts) do
    attrs = Map.new(attrs, fn {k, v} -> {to_string(k), v} end)

    source =
      attrs |> Map.get("source", existing && existing.source) |> to_string() |> String.trim()

    exact? = Map.has_key?(attrs, "spec")
    source_given? = Map.has_key?(attrs, "source")

    attrs =
      attrs
      |> Map.take(~w(label source column_ids close_after spec))
      |> Map.put("source", source)
      |> put_columns(board)
      |> put_close_after()

    cond do
      label_missing?(attrs, existing) ->
        {:error, "Give the button a label."}

      exact? ->
        exact(attrs, source_given?)

      source == "" ->
        {:error, "Say what the button does."}

      existing && existing.source == source ->
        {:ok, attrs}

      true ->
        with {:ok, ai_opts} <- parser_opts(opts),
             {:ok, spec} <- Parser.parse_button(board, source, ai_opts) do
          {:ok, Map.put(attrs, "spec", spec)}
        end
    end
  end

  # A spec given exactly (the API's `spec`, #4527): checked and kept as it
  # is, with no model, as an automation's `spec` is. The sentence, when none
  # comes with it, is what the spec does in words, so the settings list and
  # a later edit read true.
  defp exact(attrs, source_given?) do
    case Spec.validate_button(attrs["spec"]) do
      {:ok, spec} ->
        source =
          if source_given? and attrs["source"] != "",
            do: attrs["source"],
            else: Spec.button_summary(spec)

        {:ok, Map.merge(attrs, %{"spec" => spec, "source" => source})}

      {:error, message} ->
        {:error, "The spec #{message}."}
    end
  end

  # A new button needs a label; an edit that sends one can't blank it.
  defp label_missing?(attrs, nil), do: blank?(attrs["label"])
  defp label_missing?(%{"label" => label}, _existing), do: blank?(label)
  defp label_missing?(_attrs, _existing), do: false

  defp blank?(value), do: String.trim(to_string(value || "")) == ""

  defp put_columns(%{"column_ids" => ids} = attrs, board) do
    wanted =
      ids
      |> List.wrap()
      |> Enum.flat_map(fn id ->
        case Integer.parse(to_string(id)) do
          {id, ""} -> [id]
          _ -> []
        end
      end)

    own = MapSet.new(board.columns, & &1.id)
    Map.put(attrs, "column_ids", wanted |> Enum.filter(&MapSet.member?(own, &1)) |> Enum.uniq())
  end

  defp put_columns(attrs, _board), do: attrs

  defp put_close_after(%{"close_after" => value} = attrs),
    do: Map.put(attrs, "close_after", Enum.member?([true, "true", "on", "1"], value))

  defp put_close_after(attrs), do: attrs

  # The model is the author's own (see `Slipdock.AI.provider/1`), as for a
  # rule written from text.
  defp parser_opts(opts) do
    case opts[:created_by] do
      %User{} = user ->
        {:ok, opts |> Keyword.delete(:created_by) |> Keyword.put(:user, user)}

      _ ->
        {:error, "Writing a quick action needs to know who is asking, to use their AI model."}
    end
  end

  defp check_count(board) do
    count = Repo.aggregate(from(q in QuickAction, where: q.board_id == ^board.id), :count)

    if count >= @max_actions,
      do: {:error, "A board can have at most #{@max_actions} quick actions."},
      else: :ok
  end

  defp next_position(board_id) do
    (Repo.one(from(q in QuickAction, where: q.board_id == ^board_id, select: max(q.position))) ||
       -1) + 1
  end

  # An email goes only to people who can read the board, as a rule's does
  # (`Slipdock.Automations.allowed_recipients/2`, checked again at send time).
  defp check_recipients(changeset, board) do
    wanted =
      case Ecto.Changeset.get_change(changeset, :spec) do
        %{} = spec ->
          spec
          |> Spec.actions()
          |> Enum.filter(&(&1["type"] == "email"))
          |> Enum.flat_map(&List.wrap(&1["to"]))
          |> Enum.map(&to_string/1)
          |> Enum.uniq()

        _ ->
          []
      end

    case wanted != [] && Automations.allowed_recipients(board, wanted) do
      {_, [_ | _] = refused} ->
        Ecto.Changeset.add_error(
          changeset,
          :spec,
          "can only email people who can see this board, not #{Enum.join(refused, ", ")}"
        )

      _ ->
        changeset
    end
  end

  defp board(board_id), do: Board |> Repo.get!(board_id) |> Repo.preload([:columns, :tags])

  defp result({:ok, action}), do: {:ok, action}

  defp result({:error, %Ecto.Changeset{} = changeset}),
    do: {:error, ChangesetErrors.message(changeset, separator: ": ")}

  defp log(%QuickAction{} = action, message),
    do: Slipdock.Boards.ActivityLog.log_activity(action.board_id, nil, "automation", message)

  defp tap_ok({:ok, value} = result, fun) do
    fun.(value)
    result
  end

  defp tap_ok(result, _fun), do: result
end

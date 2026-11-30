defmodule SlipdockWeb.API.CardWrites do
  @moduledoc """
  Creating and changing cards on somebody's behalf, shared by the HTTP API
  (`SlipdockWeb.API.CardController`) and the MCP tools (`SlipdockWeb.MCP`),
  so a card written either way goes through the same checks.

  `auth` is a conn, or anything with the same `assigns` — `current_user` and
  `api_token` — which is all `SlipdockWeb.API.Authorize` reads. Failures are
  the API's `{:error, status, message}` shapes, which the API's fallback
  controller answers and MCP turns into tool errors.
  """
  alias Slipdock.Boards
  alias Slipdock.Boards.{Board, Card}

  @card_fields ~w(title short_name description priority flags start_date due_date date_precision completed percent_complete time_spent time_estimate time_unit log_time color border_top border_right border_bottom border_left bar evidence evidence_commit evidence_branch evidence_tests evidence_suite evidence_pr evidence_no_code profile release_when_done paths caused_by missed_by)

  @doc "The card fields a create or update takes as they are."
  def card_fields, do: @card_fields

  # `origin` (#2778) only on a create, and only a generator named from
  # inside a job: `Slipdock.Origin` refuses the rest.
  @create_keys @card_fields ++ ~w(column tags assignee assignees archived origin)

  @doc "Every key a create takes (`Ops.AddCard`'s params are these)."
  def create_keys, do: @create_keys

  @doc """
  `:ok`, or a 422 naming the keys of a create's `params` that it doesn't
  take, so a typo (`archved` for `archived`) is refused rather than quietly
  dropped from a card that is made anyway. `ignore` are keys the caller
  put there itself, such as the path's `board`.
  """
  def check_create_keys(params, ignore \\ []) do
    case params
         |> Map.keys()
         |> Enum.reject(&(Enum.member?(@create_keys, &1) or Enum.member?(ignore, &1))) do
      [] ->
        :ok

      unknown ->
        {:error, :unprocessable_entity,
         "a new card has no #{if match?([_], unknown), do: "field", else: "fields"} " <>
           "#{unknown |> Enum.sort() |> Enum.map_join(", ", &inspect/1)}. " <>
           "It takes: #{@create_keys |> Enum.sort() |> Enum.join(", ")}."}
    end
  end

  @doc """
  A new card on `board`, which the caller has already been checked to write.
  `params` are the API's: `column`, `tags`, `assignee`/`assignees`, the
  plain fields, and `archived` to file it away as soon as it is made (a
  record of something already finished with, say).
  """
  def create(auth, board, params) do
    user = auth.assigns.current_user

    with {:ok, archived} <- archived?(params["archived"]),
         {:ok, column} <- resolve_column(board, params["column"]),
         {:ok, tags} <- resolve_tags(board, params["tags"]),
         {:ok, assignee} <- resolve_assignees(board, params, user),
         {:ok, card} <-
           Boards.Cards.create_card(
             column,
             params |> Map.take(["origin" | @card_fields]) |> Map.merge(assignee),
             by: user,
             # An incident's cause is checked through the token's scope (#1946).
             token: auth.assigns[:api_token],
             actor: Slipdock.Actor.from_conn(auth)
           ),
         {:ok, _} <- maybe_set_tags(card, tags),
         {:ok, _} <- maybe_archive(card, archived) do
      {:ok, Boards.Cards.get_card!(card.id)}
    end
  end

  defp archived?(value) when value in [true, "true"], do: {:ok, true}
  defp archived?(value) when value in [nil, false, "false"], do: {:ok, false}
  defp archived?(_), do: {:error, :unprocessable_entity, "archived must be true or false"}

  defp maybe_archive(card, true), do: Boards.Cards.archive_card(card)
  defp maybe_archive(card, false), do: {:ok, card}

  @doc """
  Changes `card`, which the caller has already been checked to write: the
  plain fields, `add_flags`/`remove_flags`, `tags`/`add_tags`/`remove_tags`,
  the assignee keys, `column` (to the bottom of it) and custom `fields`.
  """
  def update(auth, card, params) do
    user = auth.assigns.current_user
    board = Boards.get_board!(card.board_id)

    with {:ok, tags} <- resolve_tags(board, params["tags"]),
         {:ok, add} <- resolve_tags(board, params["add_tags"]),
         {:ok, remove} <- resolve_tags(board, params["remove_tags"]),
         {:ok, assignee} <- resolve_assignees(card, params, user),
         {:ok, card} <-
           Boards.Cards.update_card(card, Map.merge(card_attrs(card, params), assignee),
             by: user,
             # An incident's cause is checked through the token's scope (#1946).
             token: auth.assigns[:api_token],
             actor: Slipdock.Actor.from_conn(auth)
           ),
         {:ok, _} <- maybe_set_tags(card, tags),
         {:ok, _} <- maybe_adjust_tags(card, add, remove),
         {:ok, _} <- maybe_move(board, card, params["column"], Slipdock.Actor.from_conn(auth)),
         :ok <- maybe_set_fields(board, card, params["fields"]) do
      {:ok, Boards.Cards.get_card!(card.id)}
    end
  end

  ## The pieces, which the controller's other actions use too ---------------

  # `fields` is a map of field key (or name/id) to value; "" clears.
  def maybe_set_fields(_board, _card, nil), do: :ok

  def maybe_set_fields(board, card, values) when is_map(values) do
    Enum.reduce_while(values, :ok, fn {ref, value}, :ok ->
      case Slipdock.Fields.find_field(
             Slipdock.Fields.list_fields(Slipdock.Boards.Board.root_id(board)),
             ref
           ) do
        nil ->
          {:halt, {:error, :not_found, "field #{ref}"}}

        field ->
          case Slipdock.Fields.set_value(Boards.Cards.get_card!(card.id), field, value) do
            {:ok, _} -> {:cont, :ok}
            {:error, message} -> {:halt, {:error, :unprocessable_entity, message}}
          end
      end
    end)
  end

  def maybe_set_fields(_, _, _), do: {:error, :unprocessable_entity, "fields must be an object"}

  # The change a completion reports (#2017), read by
  # `Slipdock.Verified.profile_raise/3` and never stored on the card.
  @change_fields ~w(changed_lines changed_files)

  def card_attrs(%Card{} = card, params) do
    attrs = Map.take(params, @card_fields ++ @change_fields)

    flags =
      card.flags
      |> then(fn flags ->
        if params["add_flags"],
          do: Enum.uniq(flags ++ List.wrap(params["add_flags"])),
          else: flags
      end)
      |> then(fn flags ->
        if params["remove_flags"], do: flags -- List.wrap(params["remove_flags"]), else: flags
      end)

    if params["add_flags"] || params["remove_flags"],
      do: Map.put(attrs, "flags", flags),
      else: attrs
  end

  @doc """
  Writes the card's handoff from a request's params, as the API and MCP both
  take them: `next_step` and `body`, or `clear` true to clear it. `via` says
  which way it came in.
  """
  def write_handoff(card, user, params, via) do
    if Enum.member?([true, "true"], params["clear"]) do
      Boards.Handoffs.clear_handoff(card, user, %{via: via})
    else
      Boards.Handoffs.leave_handoff(card, user, %{
        next_step: params["next_step"],
        body: params["body"],
        via: via
      })
    end
  end

  @doc """
  Deletes the card's current handoff (#1214), as the API and MCP both do:
  whoever can edit the card, or the handoff's own author while they can
  comment on it. Answers the deleted handoff; the one before it, if any, is
  current again.
  """
  def delete_handoff(auth, card) do
    user = auth.assigns.current_user

    with :ok <- SlipdockWeb.API.Authorize.card(auth, card, :comment),
         %Boards.Handoff{} = handoff <- Boards.Handoffs.current_handoff(card) || {:error, :none} do
      can_write? = SlipdockWeb.API.Authorize.card(auth, card, :write) == :ok

      if Boards.Handoffs.may_delete_handoff?(handoff, user, can_write?),
        do: Boards.Handoffs.delete_handoff(card),
        else:
          {:error, :forbidden,
           "only its author or someone who can edit the card may delete a handoff"}
    end
    |> case do
      {:error, :none} -> {:error, :not_found, "handoff"}
      other -> other
    end
  end

  @doc """
  Decides a card waiting for verification (#1633), for the API and MCP:
  `decision` (accept or reject), `reason` and `commit`. Needs write on the
  card; `Slipdock.Verified.decide/5` says the rest.
  """
  def verify(auth, card, params) do
    with :ok <- SlipdockWeb.API.Authorize.card(auth, card, :write) do
      Slipdock.Verified.decide(
        card,
        params["decision"],
        params,
        Slipdock.Actor.from_conn(auth),
        auth.assigns.current_user
      )
    end
  end

  @doc """
  Opens a wait on `card` from a request's params, as the API and MCP both
  take them (#1114): `needs`, `questions` (a numbered series, #1220:
  `needs` may then be left out), `on` (a person — id, email or "me" — or
  nothing for anyone), `choices`, `job_id` and `question`, the kind of
  question (#1949: product, ux, security, release or other), which picks
  who it goes to when `on` names nobody (`Slipdock.WaitRoutes`). Needs
  write on the card.

  With no `job_id`, a wait opened on the token of a session runner that is
  working on this card now is asked from that job (KTD4).
  """
  def open_wait(auth, card, params) do
    user = auth.assigns.current_user

    with :ok <- SlipdockWeb.API.Authorize.card(auth, card, :write),
         {:ok, on} <- wait_on(card, user, params["on"]),
         {:ok, choices} <- wait_choices(params["choices"]),
         {:ok, questions} <- wait_questions(params["questions"]) do
      job_id =
        case params["job_id"] do
          blank when blank in [nil, ""] ->
            Slipdock.Runners.session_job_on_card(auth.assigns[:api_token], card.id)

          id ->
            id
        end

      Boards.Waits.open_wait(card, Slipdock.Actor.from_conn(auth), %{
        "needs" => params["needs"],
        "choices" => choices,
        "questions" => questions,
        "on_user_id" => on,
        "job_id" => job_id,
        "question" => params["question"],
        # The choice it proposes (#2096), from 1: one click to agree.
        "default_choice" => params["default"]
      })
      |> wait_result()
    end
  end

  defp wait_on(_card, _user, blank) when blank in [nil, "", "anyone"], do: {:ok, nil}

  defp wait_on(card, user, ref) do
    case Boards.Cards.resolve_assignees(card, user, [ref]) do
      {:ok, [id]} ->
        {:ok, id}

      _ ->
        {:error, :unprocessable_entity,
         "on: nobody who can open card ##{card.id} matches #{inspect(to_string(ref))}"}
    end
  end

  defp wait_choices(nil), do: {:ok, []}
  defp wait_choices(choice) when is_binary(choice), do: {:ok, [choice]}

  defp wait_choices(choices) when is_list(choices) do
    if Enum.all?(choices, &is_binary/1),
      do: {:ok, choices},
      else: {:error, :unprocessable_entity, "choices must be a list of strings"}
  end

  defp wait_choices(_), do: {:error, :unprocessable_entity, "choices must be a list of strings"}

  defp wait_questions(nil), do: {:ok, []}
  defp wait_questions(question) when is_binary(question), do: {:ok, [question]}

  defp wait_questions(questions) when is_list(questions) do
    if Enum.all?(questions, &is_binary/1),
      do: {:ok, questions},
      else: {:error, :unprocessable_entity, "questions must be a list of strings"}
  end

  defp wait_questions(_),
    do: {:error, :unprocessable_entity, "questions must be a list of strings"}

  @doc """
  Answers `card`'s open wait from a request's params: `answers` (one per
  question, #1220), `answer` (text), `choice` (its number, from 1), or
  `skip: true` to skip the questions and move the card on. Needs write on
  the card.
  """
  def answer_wait(auth, card, params) do
    with :ok <- SlipdockWeb.API.Authorize.card(auth, card, :write) do
      card
      |> Boards.Waits.answer_wait(Slipdock.Actor.from_conn(auth), %{
        "answer" => params["answer"],
        "answers" => params["answers"],
        "choice" => params["choice"],
        "skip" => params["skip"]
      })
      |> wait_result()
    end
  end

  @doc """
  Withdraws `card`'s open wait: whoever may change the card may, and so may
  whoever opened it. `reason` says why: an agent withdrawing a wait it didn't
  open must give one (#2096), and the comment carries it.
  """
  def withdraw_wait(auth, card, params \\ %{}) do
    user = auth.assigns.current_user
    wait = Boards.Waits.current_wait(card)
    opener? = wait != nil and user != nil and wait.opened_by_id == user.id

    with :ok <-
           SlipdockWeb.API.Authorize.card(auth, card, if(opener?, do: :read, else: :write)) do
      card
      |> Boards.Waits.withdraw_wait(Slipdock.Actor.from_conn(auth), reason: params["reason"])
      |> wait_result()
    end
  end

  # A wait that is already open, or already closed, is a conflict with the
  # card's state; anything else wrong with the request is a 422.
  defp wait_result({:ok, wait}), do: {:ok, wait}
  defp wait_result({:error, %Ecto.Changeset{}} = error), do: error

  defp wait_result({:error, message}) when is_binary(message) do
    status =
      if message =~ ~r/already (has an open wait|answered|skipped|withdrawn|closed)/,
        do: :conflict,
        else: :unprocessable_entity

    {:error, status, message}
  end

  @doc "The card with this id, whoever may read it — check that next."
  def fetch_card(id) do
    with {int, ""} <- Integer.parse(to_string(id)),
         %Card{} = card <- Boards.Cards.get_card(int) do
      {:ok, card}
    else
      _ -> {:error, :not_found, "card"}
    end
  end

  # Default column: the first one on the board.
  def resolve_column(board, nil) do
    case Boards.get_board!(board.id).columns do
      [first | _] -> {:ok, first}
      [] -> {:error, :bad_request, "board has no columns"}
    end
  end

  def resolve_column(board, ref) do
    case Boards.find_column(board, ref) do
      {:ok, col} -> {:ok, col}
      _ -> {:error, :not_found, "column #{inspect(ref)}"}
    end
  end

  def resolve_tags(_board, nil), do: {:ok, nil}

  def resolve_tags(board, names) when is_list(names) do
    Enum.reduce_while(names, {:ok, []}, fn
      name, {:ok, acc} when is_binary(name) or is_integer(name) ->
        case Boards.find_tag(board, name) do
          {:ok, tag} -> {:cont, {:ok, acc ++ [tag]}}
          _ -> {:halt, {:error, :unprocessable_entity, unknown_tag(board, name)}}
        end

      _other, _acc ->
        {:halt, {:error, :unprocessable_entity, "tags must be a list of tag names"}}
    end)
  end

  def resolve_tags(board, name) when is_binary(name), do: resolve_tags(board, [name])

  def resolve_tags(_board, _other),
    do: {:error, :unprocessable_entity, "tags must be a list of tag names"}

  # Tags are made on the board, never by naming one on a card, so the way out
  # of a typo is to know which there are.
  defp unknown_tag(board, name) do
    on = "no tag #{inspect(to_string(name))} on board #{board.code || board.id}"

    case board |> Board.root_id() |> Boards.Tags.list_tags() do
      [] -> on <> "; it has no tags (they are made on the board, not by naming one here)"
      tags -> on <> "; its tags are: " <> Enum.map_join(tags, ", ", & &1.name)
    end
  end

  def maybe_set_tags(_card, nil), do: {:ok, nil}
  def maybe_set_tags(card, tags), do: Boards.Cards.set_card_tags(card, tags)

  def maybe_adjust_tags(_card, nil, nil), do: {:ok, nil}

  def maybe_adjust_tags(card, add, remove) do
    Boards.Cards.set_card_tags(
      card,
      adjusted_tags(Boards.Cards.get_card!(card.id).tags, add, remove)
    )
  end

  defp adjusted_tags(current, add, remove) do
    remove_ids = Enum.map(remove || [], & &1.id)
    kept = Enum.reject(current, &Enum.member?(remove_ids, &1.id))
    kept ++ Enum.reject(add || [], fn t -> Enum.any?(kept, &(&1.id == t.id)) end)
  end

  @doc """
  The board tags a request asks of a page: `tags`, `add_tags` and
  `remove_tags`, by name, on the page's root board as a card's are. Call it
  before changing anything, so an unknown tag refuses the whole request, then
  hand the answer to `apply_page_tags/2`. Never `note_tags`, which are the
  note's own text.
  """
  def resolve_page_tags(board, params) do
    with {:ok, tags} <- resolve_tags(board, params["tags"]),
         {:ok, add} <- resolve_tags(board, params["add_tags"]),
         {:ok, remove} <- resolve_tags(board, params["remove_tags"]) do
      {:ok, {tags, add, remove}}
    end
  end

  @doc "Applies `resolve_page_tags/2`'s answer: `tags` replaces, then add and remove adjust."
  def apply_page_tags(page, {nil, nil, nil}), do: {:ok, page}

  def apply_page_tags(page, {tags, add, remove}) do
    current = tags || Slipdock.Wiki.tags(Slipdock.Wiki.get_page!(page.id))
    Slipdock.Wiki.set_tags(page, adjusted_tags(current, add, remove))
  end

  def maybe_move(board, card, ref, actor \\ Slipdock.Actor.unknown())

  def maybe_move(_board, _card, nil, _actor), do: {:ok, nil}

  def maybe_move(board, card, ref, actor) do
    with {:ok, column} <- resolve_column(board, ref) do
      if column.id == card.column_id do
        {:ok, nil}
      else
        # A move a board's checks refuse (#1620) is the request's answer.
        case Boards.Cards.move_card_to_index(card, column, :bottom, actor: actor) do
          :ok ->
            {:ok, nil}

          {:error, :wrong_board} ->
            {:error, :unprocessable_entity, "that list is on another board"}

          refused ->
            refused
        end
      end
    end
  end

  def parse_index(nil), do: :bottom
  def parse_index("top"), do: :top
  def parse_index("bottom"), do: :bottom
  def parse_index(i) when is_integer(i), do: i

  def parse_index(s) when is_binary(s) do
    case Integer.parse(s) do
      {i, ""} -> i
      _ -> :bottom
    end
  end

  def parse_index(_), do: :bottom

  # Who the card is assigned to, as people's emails ("me" is whoever is
  # asking). `assignees` is the whole set and `assignee` one person — both
  # replace who is on it, and "" / null / [] unassigns. `add_assignees` and
  # `remove_assignees` change the set without restating it. Absent leaves it
  # alone. `target` is the card, or the board a new one is going on.
  #
  # Only people the caller can see and who can read the card can be put on it
  # (`Boards.Cards.resolve_assignees/3`), and anybody else is the same 404 whether
  # or not the address has an account, so this is not a way to find out who
  # does. Taking somebody off looks only at who is on the card already.
  def resolve_assignees(target, params, me) do
    [
      {"assignees", "assignee_ids"},
      {"assignee", "assignee_ids"},
      {"add_assignees", "add_assignee_ids"},
      {"remove_assignees", "remove_assignee_ids"}
    ]
    |> Enum.filter(fn {key, _} -> Map.has_key?(params, key) end)
    # `assignees` wins over `assignee` when a caller sends both.
    |> Enum.uniq_by(&elem(&1, 1))
    |> Enum.reduce_while({:ok, %{}}, fn {key, attr}, {:ok, acc} ->
      case user_ids(target, attr, emails(params[key]), me) do
        {:ok, ids} -> {:cont, {:ok, Map.put(acc, attr, ids)}}
        {:error, {:not_found, ref}} -> {:halt, {:error, :not_found, "user #{ref}"}}
      end
    end)
  end

  def emails(value) do
    value
    |> List.wrap()
    |> Enum.flat_map(&if(is_binary(&1), do: String.split(&1, ","), else: [&1]))
    |> Enum.map(&(&1 |> to_string() |> String.trim()))
    |> Enum.reject(&(&1 == ""))
  end

  def user_ids(%Card{} = card, "remove_assignee_ids", emails, me) do
    on_it = Card.assignees(Boards.Cards.get_card!(card.id))

    Enum.reduce_while(emails, {:ok, []}, fn email, {:ok, ids} ->
      wanted =
        if Enum.member?(~w(me myself mine), email), do: me.email, else: String.downcase(email)

      case Enum.find(on_it, &(&1.email == wanted)) do
        nil -> {:halt, {:error, {:not_found, email}}}
        user -> {:cont, {:ok, ids ++ [user.id]}}
      end
    end)
  end

  def user_ids(target, _attr, emails, me), do: Boards.Cards.resolve_assignees(target, me, emails)
end

defmodule SlipdockWeb.API.Authorize do
  @moduledoc """
  Permission checks for API actions; results feed the fallback controller.

  Two things decide the answer: what the user may do (`Slipdock.Access`), and
  what the API token they presented is scoped to. The token can only ever
  narrow the user's own permission — never widen it — and when it is the token
  that refused, the message says so. A scoped token that reported "you don't
  edit this card" would send somebody hunting a permission problem that is not
  there.
  """
  alias Slipdock.Access

  @doc """
  The board `ref` names, if the user can at least read it, and if they — and
  their token — have `need` on it. A board they cannot read is a 404 like one
  that does not exist (see `Slipdock.Access.find_board/2`); one they can read
  but not `need` is a 403 that says why.
  """
  def fetch_board(conn, ref, need) do
    case Access.find_board(conn.assigns.current_user, to_string(ref || "")) do
      {:ok, board} -> with :ok <- board(conn, board, need), do: {:ok, board}
      {:error, :not_found} -> {:error, :not_found, "board"}
    end
  end

  @doc """
  `:ok` unless the request's token is confined to some boards, else the
  refusal saying it is the token's scope that stopped it: for what reaches
  past any one board, as making a board does, which a confined token could
  not reach after (#3361). A session, or a token for the whole account, is
  let through.

  `what` is either what the token can't do ("create boards"), for the
  general refusal, or the name of one of the refusals below, whose words
  say more about why (#3362). Every refusal of a confined token is made
  here, so the words stay in one place (MOD-1); a check fails CI on one
  written out anywhere else (`test/slipdock/confined_token_refusals_test.exs`).
  """
  def unconfined(conn, what) do
    case conn.assigns[:api_token] do
      %{scope_boards: [_ | _]} -> {:error, :forbidden, confined(what)}
      _ -> :ok
    end
  end

  defp confined(:install_tool), do: "this token is confined to some boards, so it can't make one"

  defp confined(:enrol_machine),
    do:
      "this API token is limited to some boards, so it can't enrol a machine: machines " <>
        "belong to the account (use a token without a board limit)"

  defp confined(:manage_machines),
    do:
      "this API token is limited to some boards, so it can't manage machines: " <>
        "they belong to the account (use a token without a board limit)"

  # The assistant reads with tools scoped to the user, not the token, so a
  # confined token would get an answer drawn from the rest (#338).
  defp confined(:ask),
    do:
      "this API token's scope doesn't allow it: ask reads across every board, " <>
        "and this token is confined to some (use search, or an unscoped token)"

  defp confined(what) when is_binary(what),
    do:
      "this API token's scope doesn't allow it to #{what}: it is confined to some " <>
        "boards (see Account → API tokens). Don't retry."

  def board(conn, board, need) do
    conn
    |> level(Access.board_permission(conn.assigns.current_user, board), board.id)
    |> check(need, "board")
  end

  @doc """
  The root of `board`'s tree, if this request has `need` on it as well as on
  `board` (#2068). For what a sub-board answers with its root's (the
  overseer): reading the sub-board is not reading the root, whose cards and
  sibling sub-boards it names.
  """
  def tree_root(_conn, %Slipdock.Boards.Board{root_id: nil} = board, _need), do: {:ok, board}

  def tree_root(conn, %Slipdock.Boards.Board{root_id: id}, need) do
    root = Slipdock.Boards.get_board_record!(id)

    case board(conn, root, need) do
      :ok ->
        {:ok, root}

      {:error, :forbidden, _} ->
        {:error, :forbidden,
         "this board's overseer is its tree's root board's, which you can't #{verb(need)}"}
    end
  end

  @root_tags_refusal {:error, :forbidden,
                      "a board's tags are its tree's top board's, which you can't edit: " <>
                        "only someone who can edit the top board changes them"}

  @doc """
  `:ok` if this request may change `board`'s tag list (#2990). Tags belong
  to the tree's root, so it asks write on the root as well as on `board`,
  the user's and the token's: `Slipdock.Access.can_edit_tags?/2` with the
  token's narrowing on top.
  """
  def tags(conn, %Slipdock.Boards.Board{} = board) do
    with :ok <- board(conn, board, :write), do: root_tags(conn, board.root_id)
  end

  @doc """
  Why this request may not change `board`'s tag list, or `nil` if it may:
  what a copy or a move that left tags off says (#2990). The token's own
  refusal when its scope is what stopped it (ARCH-8).
  """
  def tags_refusal(conn, %Slipdock.Boards.Board{} = board) do
    case tags(conn, board) do
      :ok -> nil
      {:error, _status, message} -> message
    end
  end

  defp root_tags(_conn, nil), do: :ok

  defp root_tags(conn, root_id) do
    root = Slipdock.Boards.get_board_record!(root_id)

    case level(conn, Access.board_permission(conn.assigns.current_user, root), root.id) do
      {_, :scope} = narrowed -> check(narrowed, :write, "board")
      {level, _} -> if Access.can_write?(level), do: :ok, else: @root_tags_refusal
    end
  end

  defp verb(:read), do: "read"
  defp verb(:comment), do: "comment on"
  defp verb(:write), do: "edit"
  defp verb(:owner), do: "own"

  def card(conn, card, need) do
    conn
    |> level(Access.card_permission(conn.assigns.current_user, card), card.board_id)
    |> check(need, "card")
  end

  @doc """
  Whether this request sees an `anyone`-tier job's text (#3535): the prompt
  it was queued with, filled from its card, and its card's title
  (`SlipdockWeb.API.JSON.job/2`). The owner of `subject` (the job's card,
  or the board a list of jobs is read from) does, their token's scope
  allowing; nobody below them does, and neither does a read made under a
  runner job (`x-slipdock-job`), which is an agent's, not the owner's.
  """
  def job_text?(conn, %Slipdock.Boards.Board{} = board),
    do: board(conn, board, :owner) == :ok and not under_job?(conn)

  def job_text?(conn, %Slipdock.Boards.Card{} = card),
    do: card(conn, card, :owner) == :ok and not under_job?(conn)

  defp under_job?(conn) do
    Enum.any?(
      [Slipdock.Actor.from_conn(conn), Slipdock.Actor.current()],
      &is_integer(Map.get(&1, :job_id))
    )
  end

  def page(conn, page, need) do
    conn
    |> level(Access.page_permission(conn.assigns.current_user, page), page.board_id)
    |> check(need, "page")
  end

  def folder(conn, folder, need) do
    conn
    |> level(Access.folder_permission(conn.assigns.current_user, folder), folder.board_id)
    |> check(need, "folder")
  end

  @doc """
  `subject` (a card, a list of cards, or a board) with the cards at the far
  end of its dependencies that this request can't read hidden — see
  `Slipdock.Access.hide_unreadable_dependencies/3`. Pass anything rendered
  with dependencies through it.
  """
  def visible(conn, subject),
    do:
      Access.hide_unreadable_dependencies(
        conn.assigns.current_user,
        subject,
        conn.assigns[:api_token]
      )

  defp level(conn, level, board_id),
    do: Access.narrow(level, conn.assigns[:api_token], board_id)

  defp check({level, why}, :read, what),
    do: if(Access.can_read?(level), do: :ok, else: forbidden(what, "read", why))

  # A commenter (#863) joins the discussion without editing the thing itself.
  defp check({level, why}, :comment, what),
    do: if(Access.can_comment?(level), do: :ok, else: forbidden(what, "comment on", why))

  defp check({level, why}, :write, what),
    do: if(Access.can_write?(level), do: :ok, else: forbidden(what, "edit", why))

  defp check({level, why}, :owner, what),
    do: if(Access.owner?(level), do: :ok, else: forbidden(what, "own", why))

  defp forbidden(what, verb, :scope),
    do:
      {:error, :forbidden,
       "this API token's scope doesn't allow it to #{verb} this #{what} " <>
         "(see Account → API tokens)"}

  defp forbidden(what, verb, _), do: {:error, :forbidden, "you don't #{verb} this #{what}"}
end

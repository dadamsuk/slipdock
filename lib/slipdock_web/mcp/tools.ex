defmodule SlipdockWeb.MCP.Tools do
  @moduledoc """
  The tools `/mcp` offers, and running one on somebody's behalf.

  The set is deliberately small and coarse: every schema here costs context in
  every session of every client that connects. Each tool calls the contexts
  directly and goes through `Slipdock.Access`, so what a tool can see and do is
  exactly what the HTTP API allows the same token.
  """

  alias SlipdockWeb.MCP.Tools

  @tools [
    Tools.Whoami,
    Tools.GetGuide,
    Tools.ListBoards,
    Tools.GetBoard,
    Tools.ListCards,
    Tools.GetCard,
    Tools.Search,
    Tools.Ask,
    Tools.ReadPage,
    Tools.ListPages,
    Tools.PageInfo,
    Tools.PageHistory,
    Tools.WikiInfo,
    Tools.Activity,
    Tools.DownloadFile,
    Tools.ListAutomations,
    Tools.ListTools,
    Tools.Garden,
    Tools.CreateCard,
    Tools.UpdateCard,
    Tools.MoveCard,
    Tools.Comment,
    Tools.LeaveHandoff,
    Tools.GardenDecide,
    Tools.ProposeMemoryFact,
    Tools.UploadFile,
    Tools.DeleteAttachment,
    Tools.CompleteCard,
    Tools.VerifyCard,
    Tools.StatusUpdate,
    Tools.ArchiveCard,
    Tools.DeleteCard,
    Tools.CreateList,
    Tools.CreateTag,
    Tools.DeleteList,
    Tools.CreateBoard,
    Tools.UpdateBoard,
    Tools.ArchiveBoard,
    Tools.DeleteBoard,
    Tools.WritePage,
    Tools.UpdatePage,
    Tools.QuickNote,
    Tools.CaptureConversation,
    Tools.PageTool,
    Tools.FileFolder,
    Tools.Share,
    Tools.RevertPage,
    Tools.ManageWiki,
    Tools.CardViews,
    Tools.ManageAutomation,
    Tools.QuickActions,
    Tools.InstallTool,
    Tools.SkillRegistry,
    Tools.ClaimJob,
    Tools.JobProgress,
    Tools.FinishJob,
    Tools.JobLog,
    Tools.KeepJobLog,
    Tools.ReleaseNow
  ]

  @doc """
  Every tool module offered, in the order `tools/list` gives them. The same
  for everybody: what a person may do with each is the tool's own check.
  """
  def all(_user \\ nil), do: @tools

  @doc "Every tool this server has: what the docs must describe."
  def every, do: @tools

  @doc "The tool called `name`, or nil — nil too for a tool not offered right now."
  def find(name), do: Enum.find(all(), &(&1.name() == name))

  @doc "`find/1` for one person: nil too for a tool not offered to them."
  def find(name, user), do: Enum.find(all(user), &(&1.name() == name))

  @doc "A tool as `tools/list` describes it."
  def describe(tool) do
    %{
      name: tool.name(),
      title: tool.title(),
      description: tool.description(),
      inputSchema: tool.input_schema(),
      annotations: annotations(tool)
    }
  end

  # Hints, not guarantees, as far as the client is concerned: it uses them to
  # decide what to run without asking. `destructiveHint` marks the writes that
  # can overwrite what somebody wrote, and the deletes, which nothing undoes —
  # archiving, which restoring undoes, is not destructive.
  defp annotations(tool) do
    if tool.read_only?() do
      %{title: tool.title(), readOnlyHint: true, openWorldHint: false}
    else
      Code.ensure_loaded(tool)
      destructive = function_exported?(tool, :destructive?, 0) and tool.destructive?()

      %{
        title: tool.title(),
        readOnlyHint: false,
        destructiveHint: destructive,
        openWorldHint: false
      }
    end
  end

  @doc """
  Runs `tool` for the context's token. Always a tool result — `{:ok, data}` or
  `{:error, message}` — whatever the tool does, so a bug in one tool comes back
  to the model as a failed call rather than taking the request down with it.
  """
  def call(tool, args, %{token: token} = context) when is_map(args) do
    cond do
      read_only_token?(token) and writes?(tool, args) ->
        {:error,
         "this API token is read-only, so it can't #{tool.name()}. " <>
           "Don't retry: connect again with write access, or use a write token " <>
           "(Account → API tokens)."}

      unknown = unknown_arguments(tool, args) ->
        {:error, unknown}

      true ->
        args |> tool.call(context) |> refused()
    end
  rescue
    # A write the context refused (`Slipdock.Policy`, #3171), which the tool
    # matched as a success: the refusal, as every tool answers one.
    e ->
      case refusal_in(e) do
        %Slipdock.Policy.Refused{} = refused -> SlipdockWeb.MCP.Args.refusal({:error, refused})
        nil -> crashed(tool, e, __STACKTRACE__)
      end
  end

  def call(_tool, _args, _context), do: {:error, "arguments must be an object"}

  defp crashed(tool, e, stacktrace) do
    require Logger

    Logger.error("MCP tool #{tool.name()} crashed: " <> Exception.format(:error, e, stacktrace))

    {:error, "#{tool.name()} failed on the server. Not worth retrying with the same arguments."}
  end

  # A tool that hands a context's refusal back as it came is answered as one.
  defp refused({:error, %Slipdock.Policy.Refused{}} = refused),
    do: SlipdockWeb.MCP.Args.refusal(refused)

  defp refused(result), do: result

  defp refusal_in(%{term: {:error, %Slipdock.Policy.Refused{} = refused}}), do: refused
  defp refusal_in(%{term: %Slipdock.Policy.Refused{} = refused}), do: refused
  defp refusal_in(_), do: nil

  # A schema that says additionalProperties: false means it: an argument it
  # doesn't name is refused before the tool runs, so a typo (archved for
  # archived) is an error rather than a call that quietly ignores it.
  defp unknown_arguments(tool, args) do
    case tool.input_schema() do
      %{additionalProperties: false, properties: properties} ->
        known = properties |> Map.keys() |> Enum.map(&to_string/1)

        case args
             |> Map.keys()
             |> Enum.map(&to_string/1)
             |> Enum.reject(&Enum.member?(known, &1)) do
          [] ->
            nil

          unknown ->
            "#{tool.name()} has no #{plural(unknown)} #{Enum.map_join(unknown, ", ", &inspect/1)}. " <>
              "It takes: #{known |> Enum.sort() |> Enum.join(", ")}."
        end

      _ ->
        nil
    end
  end

  defp plural([_]), do: "argument"
  defp plural(_), do: "arguments"

  @doc """
  A card in a listing (`get_board`, `list_cards`): enough to choose one, not
  to work it — `get_card` has the rest. No description, comments or
  checklist (#3176): a board's descriptions were most of what an agent paid
  for a look at it. Its place in the list goes too (the order says it), and
  a field with nothing in it (null, an empty list) is left out.
  `descriptions: true` keeps the description in, for a client that wants
  them all in one call.
  """
  def card_brief(card, opts \\ []) do
    full = card_line(card)

    full
    |> Map.drop([:description, :short_name, :position, :usual_stay])
    |> Map.reject(fn {_, v} -> v == nil or v == [] end)
    |> then(&if(opts[:descriptions], do: Map.put(&1, :description, full.description), else: &1))
  end

  @doc """
  A card as a write answers it (see `card_written/2`): the brief's fields,
  with the description and where it sits in its list.
  """
  def card_line(card) do
    full = SlipdockWeb.API.JSON.card(card)

    full
    |> Map.take([
      :id,
      :title,
      :short_name,
      :description,
      :column,
      :position,
      :priority,
      :flags,
      :tags,
      :due_date,
      :completed,
      :percent_complete,
      :blocked,
      :origin
    ])
    |> Map.merge(%{
      assignees: Enum.map(full.assignees, & &1.email),
      blocked_by: Enum.map(full.blocked_by, & &1.id),
      subcards:
        full.sub_board &&
          %{board: full.sub_board.id, done: full.sub_board.completed, total: full.sub_board.total},
      stand_in_for: full.stand_in_for && full.stand_in_for.id
    })
    |> then(&if(full.archived_at, do: Map.put(&1, :archived, true), else: &1))
    # Who clears each flag (#2624), when it has any.
    |> then(
      &if(full.flag_attention != %{},
        do: Map.put(&1, :flag_attention, full.flag_attention),
        else: &1
      )
    )
    # Its profile (#1951), when it has one, and where it came from (#2018).
    |> then(&if(p = full[:profile], do: Map.put(&1, :profile, p), else: &1))
    |> then(
      &if(full[:profile] && full[:profile_source],
        do: Map.put(&1, :profile_source, full[:profile_source]),
        else: &1
      )
    )
    |> then(
      &if(full.snoozed_until, do: Map.put(&1, :snoozed_until, full.snoozed_until), else: &1)
    )
    # The state line, driver and age (#1117), as the card's tile shows them,
    # and the runner loop holding it beside its assignees (#2027).
    |> Map.merge(
      Map.take(full, [:state, :held, :loop, :driver, :age, :usual_stay, :over_usual, :stuck])
    )
  end

  @doc """
  A card written by a tool, as the tool answers it: the card in brief and where
  it is. Unlike a listing it always says whether the card is archived, so a
  write that was meant to archive and didn't is visible in the answer.
  """
  def card_written(card, base_url) do
    card
    |> card_line()
    |> Map.put_new(:archived, false)
    |> Map.merge(%{
      board_id: card.board_id,
      url: base_url <> "/boards/#{card.board_id}/cards/#{card.id}"
    })
  end

  # A tool that writes only for some arguments (garden's run) says which; any
  # other is read-only or not as a whole.
  defp writes?(tool, args) do
    Code.ensure_loaded(tool)

    if function_exported?(tool, :writes?, 1),
      do: tool.writes?(args),
      else: not tool.read_only?()
  end

  defp read_only_token?(%{scope: "read"}), do: true
  defp read_only_token?(_), do: false
end

defmodule SlipdockWeb.MCP.Tools.Search do
  @moduledoc "Semantic search over every card and wiki page the connection can read."
  @behaviour SlipdockWeb.MCP.Tool

  alias SlipdockWeb.MCP.Args

  @max 30

  @impl true
  def name, do: "search"

  @impl true
  def title, do: "Search"

  @impl true
  def description,
    do:
      "Search cards, comments and wiki pages by meaning, across every board you can read " <>
        "or one board; folder (memory/) keeps it to pages in that folder and below. " <>
        "Search before writing. A card's id (#123) or link as q finds that card, archived or not."

  @impl true
  def input_schema do
    %{
      type: "object",
      properties: %{
        q: %{type: "string", description: "What to look for, in words."},
        board: %{type: "string", description: "Only this board (id, code or name)."},
        kind: %{type: "string", enum: ["all", "card", "page", "file"]},
        folder: %{
          type: "string",
          description:
            "Only pages in this wiki folder and its subfolders, by path from the wiki's " <>
              "root (memory/, Design/Decisions). Leaves out cards and files."
        },
        archived: %{type: "boolean", description: "Include archived cards. Default false."},
        limit: %{type: "integer", description: "Default 10, max #{@max}."}
      },
      required: ["q"],
      additionalProperties: false
    }
  end

  @impl true
  def read_only?, do: true

  @impl true
  def call(args, %{user: user, token: token} = context) do
    with {:ok, q} <- Args.required(args, "q"),
         {:ok, limit} <- Args.limit(args, "limit", 10, @max),
         {:ok, kind} <- kind(args),
         {:ok, board_id} <- board_id(args, context),
         {:ok, folder} <- Args.optional(args, "folder"),
         {:ok, results} <-
           Slipdock.Search.search(user, q,
             limit: limit,
             archived: args["archived"] == true,
             board_id: board_id,
             kind: kind,
             folder: folder,
             token: token
           ) do
      results = Enum.map(results, &result(&1, context.base_url))

      {:ok, %{query: q, count: length(results), results: results}}
    end
  end

  defp kind(args) do
    case args["kind"] do
      k when k in [nil, "", "all"] -> {:ok, :all}
      "card" -> {:ok, :card}
      "page" -> {:ok, :page}
      "file" -> {:ok, :file}
      _ -> {:error, "kind must be card, page, file or all"}
    end
  end

  defp board_id(args, context) do
    with {:ok, ref} when is_binary(ref) <- Args.optional(args, "board"),
         {:ok, board} <-
           Args.refusal(SlipdockWeb.API.Authorize.fetch_board(Args.auth(context), ref, :read)) do
      {:ok, board.id}
    end
  end

  defp result(%{card: card} = r, base) when not is_nil(card) do
    %{
      kind: "card",
      id: card.id,
      title: card.title,
      board: card.board.code,
      column: card.column && card.column.name,
      completed: card.completed,
      archived: not is_nil(card.archived_at),
      score: Float.round(r.score, 3),
      excerpt: excerpt(r),
      url: base <> "/boards/#{card.board_id}/cards/#{card.id}"
    }
    |> Map.merge(best_match(r, card, base))
  end

  defp result(%{file: %{} = file} = r, base) do
    %{
      kind: "file",
      id: file.id,
      title: file.name,
      board: file.board.code,
      score: Float.round(r.score, 3),
      excerpt: excerpt(r),
      url: base <> Slipdock.Wiki.Files.open_path(file)
    }
    |> Map.merge(best_match(r, file, base))
  end

  defp result(%{page: page} = r, base) do
    %{
      kind: "page",
      code: page.code,
      title: page.title,
      board: page.board.code,
      summary: page.summary,
      score: Float.round(r.score, 3),
      excerpt: excerpt(r),
      url: base <> "/boards/#{page.board_id}/wiki/#{page.slug}"
    }
    |> Map.merge(best_match(r, page, base))
  end

  # What the excerpt is from — "comment", "transcript of call.mp3, part 2 of
  # 5" — and the link straight to it, so a reply can point there.
  defp best_match(%{matches: [m | _]}, subject, base),
    do: %{
      matched: SlipdockWeb.SearchLinks.label(m),
      match_url: base <> SlipdockWeb.SearchLinks.path(subject, m)
    }

  defp best_match(_r, _subject, _base), do: %{}

  defp excerpt(%{matches: [m | _]}), do: String.slice(m.body || "", 0, 300)
  defp excerpt(_), do: nil
end

defmodule Slipdock.SearchFolderFixtures do
  @moduledoc """
  A wiki for testing search's `folder` filter (#4378) on every door: pages
  saying the same words in `memory/`, deeper in it, in folders whose names
  only look like it, at the wiki's root, on a stranger's board, and a card
  saying them too, all indexed. The caller stubs the embeddings first
  (`Slipdock.AIStub.stub_embeddings/0`).
  """
  import Slipdock.Fixtures

  alias Slipdock.Search
  alias Slipdock.Wiki.Folders

  @words "zanzibar ferry timetable"

  @doc "The words every page and the card say; search for them."
  def words, do: @words

  @doc """
  Builds it on a new board of `owner`'s. Returns the board, the card, and
  the pages by where they are: `:top` (`memory/`), `:deep`
  (`memory/Knowledge/meta`), `:old` (`memory-old/`), `:not` (`notmemory/`),
  `:nested` (`Archive/memory/`), `:root` (no folder) and `:secret` (`memory/`
  on a stranger's board).
  """
  def build(owner) do
    board =
      board_fixture(%{"name" => "Knowledge #{System.unique_integer([:positive])}"}, owner: owner)

    page = fn board, path, user ->
      folder_id =
        case path do
          nil -> nil
          path -> board |> Folders.create(%{"name" => path}) |> ok() |> Map.fetch!(:id)
        end

      page_fixture(
        board,
        %{"title" => "Notes in #{path || "root"}", "body" => @words, "folder_id" => folder_id},
        user: user
      )
    end

    stranger = user_fixture("folder-stranger@example.com")
    theirs = board_fixture(%{"name" => "Theirs"}, owner: stranger)

    pages = %{
      top: page.(board, "memory", owner),
      deep: page.(board, "memory/Knowledge/meta", owner),
      old: page.(board, "memory-old", owner),
      not: page.(board, "notmemory", owner),
      nested: page.(board, "Archive/memory", owner),
      root: page.(board, nil, owner),
      secret: page.(theirs, "memory", stranger)
    }

    card = card_fixture(hd(board.columns), %{"title" => @words})

    {:ok, _} =
      pages |> Map.values() |> Enum.map(& &1.id) |> Search.load_pages() |> Search.index_pages()

    {:ok, _} = Search.index_card(card.id)

    %{board: board, card: card, pages: pages}
  end

  # `Folders.create/2` on a path that exists already finds it.
  defp ok({:ok, folder}), do: folder
end

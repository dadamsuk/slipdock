defmodule Slipdock.SearchFolderTest do
  @moduledoc """
  Search's `folder` filter (#4378): a wiki path keeps the results to the
  pages in that folder and every folder beneath it, with no cards or files,
  and a path nobody has finds nothing rather than failing.
  """
  # Sync, as `Slipdock.OCRSearchTest`: reading a wiki file goes through the
  # indexer, a process started at boot.
  use Slipdock.DataCase, async: false

  import Slipdock.Fixtures

  alias Slipdock.{OCR, Search, SearchFolderFixtures, TestConfig, Wiki}
  alias Slipdock.Search.Indexer
  alias Slipdock.Wiki.Folders

  setup do
    Slipdock.AIStub.share()
    Slipdock.AIStub.stub_embeddings()
    owner = user_fixture("folder-search@example.com")
    Map.put(SearchFolderFixtures.build(owner), :owner, owner)
  end

  defp found(user, opts) do
    {:ok, results} = Search.search(user, SearchFolderFixtures.words(), opts)
    results
  end

  defp page_ids(results), do: results |> Enum.map(& &1.page.id) |> Enum.sort()
  defp ids(ctx, keys), do: keys |> Enum.map(&ctx.pages[&1].id) |> Enum.sort()

  test "without a folder, everything comes back as before", ctx do
    results = found(ctx.owner, [])

    assert Enum.any?(results, &(&1.kind == "card"))
    assert ctx.pages.root.id in Enum.flat_map(results, &List.wrap(&1.page && &1.page.id))
  end

  test "memory/ is the pages in memory/ at any depth, and nothing that only looks like it", ctx do
    results = found(ctx.owner, folder: "memory/")

    assert Enum.all?(results, &(&1.kind == "page"))
    assert page_ids(results) == ids(ctx, [:top, :deep])
  end

  test "a trailing or leading slash, or none, and any case, name the same folder", ctx do
    for path <- ["memory", "/memory/", "MEMORY/", " memory "] do
      assert page_ids(found(ctx.owner, folder: path)) == ids(ctx, [:top, :deep]), path
    end
  end

  test "a deeper path keeps to that folder and beneath it", ctx do
    assert page_ids(found(ctx.owner, folder: "memory/Knowledge")) == ids(ctx, [:deep])
    assert page_ids(found(ctx.owner, folder: "Archive/memory")) == ids(ctx, [:nested])
  end

  test "an unknown folder finds nothing, without an error", ctx do
    assert {:ok, []} = Search.search(ctx.owner, SearchFolderFixtures.words(), folder: "nowhere/")

    assert {:ok, []} =
             Search.search(ctx.owner, SearchFolderFixtures.words(), folder: "memory/nowhere")

    # `meta` exists, but not at the root: a path starts at the wiki's root.
    assert {:ok, []} = Search.search(ctx.owner, SearchFolderFixtures.words(), folder: "meta")
  end

  test "a blank folder is no folder", ctx do
    assert found(ctx.owner, folder: "") |> Enum.any?(&(&1.kind == "card"))
    assert found(ctx.owner, folder: "/") |> Enum.any?(&(&1.kind == "card"))
  end

  test "never a page the reader can't open, folder or not", ctx do
    refute ctx.pages.secret.id in page_ids(found(ctx.owner, folder: "memory/"))

    stranger = Slipdock.Repo.get!(Slipdock.Accounts.User, ctx.pages.secret.created_by_id)
    assert page_ids(found(stranger, folder: "memory/")) == ids(ctx, [:secret])
  end

  test "a card named by its id is not a page in the folder", ctx do
    assert {:ok, results} = Search.search(ctx.owner, "##{ctx.card.id}", folder: "memory/")
    refute Enum.any?(results, &(&1.kind == "card"))
  end

  test "with a board, only that board's folder", ctx do
    other = board_fixture(%{"name" => "Other notes"}, owner: ctx.owner)
    {:ok, folder} = Folders.create(other, %{"name" => "memory"})

    page =
      page_fixture(other, %{"body" => SearchFolderFixtures.words(), "folder_id" => folder.id},
        user: ctx.owner
      )

    {:ok, _} = Search.index_pages(Search.load_pages([page.id]))

    assert page_ids(found(ctx.owner, folder: "memory/")) ==
             Enum.sort([page.id | ids(ctx, [:top, :deep])])

    assert page_ids(found(ctx.owner, folder: "memory/", board_id: other.id)) == [page.id]
  end

  test "a page also filed in the folder is in it", ctx do
    {:ok, memory} = Folders.find(ctx.board, "memory")
    {:ok, _} = Wiki.Placements.add(ctx.pages.root, memory, ctx.owner)

    assert page_ids(found(ctx.owner, folder: "memory/")) == ids(ctx, [:top, :deep, :root])
  end

  test "a folder filed in the folder is beneath it", ctx do
    {:ok, memory} = Folders.find(ctx.board, "memory")
    {:ok, old} = Folders.find(ctx.board, "memory-old")
    {:ok, _} = Wiki.FolderPlacements.add(old, memory, ctx.owner)

    assert page_ids(found(ctx.owner, folder: "memory/")) == ids(ctx, [:top, :deep, :old])
  end

  test "a wiki file in the folder is left out", ctx do
    TestConfig.own_uploads_dir()
    TestConfig.put(:ocr, run: fn _, _ -> {SearchFolderFixtures.words(), 0} end)
    Indexer.reset()

    source = Path.join(System.tmp_dir!(), "folder-search-#{System.unique_integer([:positive])}")
    File.write!(source, <<0x89, "PNG", 0, 0, 0, 0>>)
    on_exit(fn -> File.rm(source) end)

    {:ok, memory} = Folders.find(ctx.board, "memory")

    {:ok, _file} =
      Wiki.Files.create(ctx.board, %{name: "scan.png", folder_id: memory.id}, source, ctx.owner)

    assert OCR.run_next() == :ok
    {:ok, _} = Indexer.flush()

    assert Enum.any?(found(ctx.owner, []), &(&1.kind == "file"))
    assert page_ids(found(ctx.owner, folder: "memory/")) == ids(ctx, [:top, :deep])
  end
end

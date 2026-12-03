defmodule SlipdockWeb.Ops.ProposeMemoryFact do
  @moduledoc """
  Filing a memory fact (#4377, W-3274 part 4), defined once for REST, MCP
  and the CLI: one line proposed for a wiki page, to add or to supersede a
  named line with, and the page it came from. It becomes a gardener
  suggestion of the check `memory_fact` on the page's board
  (`Slipdock.Gardener.propose_fact/4`), which a person applies, dismisses
  or undoes on that board's Tidy-up page, and nowhere else.

  201 with the suggestion when it is new; 200 with the one filed before
  (`created: false`) when the same line, page and change was filed already,
  even dismissed: a dismissal sticks.
  """
  @behaviour SlipdockWeb.Ops.Op

  import SlipdockWeb.Ops.Shared, only: [actor: 1, fetch_page: 4]

  alias Slipdock.Gardener
  alias SlipdockWeb.API.GardenJSON, as: G

  @impl true
  def definition do
    %{
      name: "propose_memory_fact",
      title: "Propose a memory fact",
      summary:
        "Files one line for a wiki page as a tidy-up proposal a person applies or dismisses " <>
          "on the board's Tidy-up page: add it, or supersede a line (supersedes, as it reads " <>
          "now; applying notes the old text and date). source: the page it came from.",
      verb: :post,
      path: "/api/pages/:id/memory_facts",
      permission: {:page, :write},
      writes?: true,
      strict?: true,
      status: &status/1,
      params: [
        %{
          name: "page",
          type: :string,
          required: true,
          in_path: "id",
          doc: "The page the line goes on: a code like W-31, or a slug or title with board."
        },
        %{name: "board", type: :string, doc: "Board, when page is a slug or title."},
        %{name: "line", type: :string, required: true, doc: "The line, as it should read."},
        %{
          name: "change",
          type: {:enum, ["add", "supersede"]},
          doc: "add (append the line) or supersede (default with supersedes, else add)."
        },
        %{
          name: "supersedes",
          type: :string,
          doc: "For supersede: the line it replaces, exactly as it reads on the page now."
        },
        %{
          name: "source",
          type: :string,
          required: true,
          doc: "The page the fact came from (a code like W-31)."
        },
        %{name: "explanation", type: :string, doc: "Why, for the person deciding it."}
      ],
      cli: %{
        command: "garden fact",
        positional: ["page", "line..."],
        flags: %{
          "board" => %{param: "board"},
          "supersedes" => %{param: "supersedes"},
          "source" => %{param: "source"},
          "explanation" => %{param: "explanation"}
        }
      }
    }
  end

  @impl true
  def run(%{"page" => ref} = params, auth) do
    with {:ok, page} <- fetch_page(auth, ref, params["board"], :write),
         {:ok, s, how} <- refused(propose(page, params, auth)) do
      {:ok, %{suggestion: G.suggestion(s), created: how == :new}}
    end
  end

  defp propose(page, params, auth),
    do:
      Gardener.propose_fact(
        page,
        auth.assigns.current_user,
        Map.take(params, ~w(line change supersedes source explanation)),
        actor: actor(auth)
      )

  defp status(%{created: true}), do: :created
  defp status(_result), do: :ok

  defp refused({:ok, _s, _how} = ok), do: ok

  defp refused({:error, :forbidden}),
    do: {:error, :forbidden, "you can't write on that page"}

  defp refused({:error, message}) when is_binary(message),
    do: {:error, :unprocessable_entity, message}

  defp refused(error), do: error
end

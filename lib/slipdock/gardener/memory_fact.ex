defmodule Slipdock.Gardener.MemoryFact do
  @moduledoc """
  A memory fact proposal (#4377, W-3274 part 4): one line for a wiki page,
  filed by a runner or an agent for a person to apply on the Tidy-up page
  (`Slipdock.Gardener.propose_fact/4`). What it holds:

    * `line` – the line proposed, one line of text
    * the target page – where it goes (the suggestion's step's `page`)
    * `change` – `add` (append it) or `supersede` (rewrite the line named in
      `supersedes` to it, with `(previously: <old>, <date>)`)
    * `source` – the page it came from (a capture page), kept in the
      suggestion's subject as `"source"`

  It is a suggestion of the check `memory_fact` with one step, `add_line`
  or `supersede_line` (`Slipdock.Gardener.Steps`): the gardener's own
  apply, dismiss and undo, so nothing new is stored (W-1948 §Gardener).
  This module turns what was filed into that step, refusing what applying
  would refuse now.
  """

  alias Slipdock.Gardener.Steps
  alias Slipdock.Wiki.Page

  @changes ~w(add supersede)
  @max 2000

  @doc "The changes a memory fact makes: `add` or `supersede`."
  def changes, do: @changes

  @doc """
  The step `attrs` (string keys: `line`, `change`, `supersedes`) make on
  `page`: `{:ok, step}` or `{:error, sentence}`. `change` defaults to
  `supersede` when `supersedes` is given, else `add`.
  """
  def step(%Page{} = page, attrs) do
    with {:ok, line} <- one_line(attrs["line"], "line"),
         {:ok, change} <- change(attrs["change"], attrs["supersedes"]),
         {:ok, step} <- shape(change, page, line, attrs["supersedes"]),
         {:ok, _body, _line} <- Steps.line_edit(page, step) do
      {:ok, step}
    end
  end

  defp change(nil, nil), do: {:ok, "add"}
  defp change(nil, _supersedes), do: {:ok, "supersede"}
  defp change(change, _supersedes) when change in @changes, do: {:ok, change}

  defp change(other, _supersedes),
    do: {:error, "change is add or supersede, not #{inspect(other)}"}

  defp shape("add", page, line, nil),
    do: {:ok, %{"op" => "add_line", "page" => page.id, "line" => line}}

  defp shape("add", _page, _line, _supersedes),
    do: {:error, "supersedes goes with change supersede: an add names no line"}

  defp shape("supersede", page, line, supersedes) do
    with {:ok, old} <- one_line(supersedes, "supersedes") do
      if old == line,
        do: {:error, "the line is the one it supersedes: nothing would change"},
        else: {:ok, %{"op" => "supersede_line", "page" => page.id, "line" => line, "old" => old}}
    end
  end

  @doc false
  def one_line(text, name) when is_binary(text) do
    text = String.trim(text)

    cond do
      text == "" -> {:error, "#{name} is required: the line, as it reads on the page"}
      String.contains?(text, ["\n", "\r"]) -> {:error, "#{name} is one line"}
      String.length(text) > @max -> {:error, "#{name} is at most #{@max} characters"}
      true -> {:ok, text}
    end
  end

  def one_line(nil, name), do: {:error, "#{name} is required: the line, as it reads on the page"}
  def one_line(_, name), do: {:error, "#{name} is text: one line"}
end

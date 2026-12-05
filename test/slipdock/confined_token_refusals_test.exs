defmodule Slipdock.ConfinedTokenRefusalsTest do
  @moduledoc """
  One refusal for a token confined to some boards (#3362):
  `SlipdockWeb.API.Authorize.unconfined/2`. Hand-written copies spread to five
  places, each with its own words (MOD-1: authorization goes through `Access`
  and `Authorize`, never hand-rolled).

  This reads every module under `lib/` and fails on a line that tells a
  confined token from an unconfined one in order to refuse it, outside
  `Authorize` and `Access`:

    * `scope_boards: [_ | _]` matched without binding the ids;
    * `scope_boards` compared with `[]`, or passed to `Enum.empty?/1`.

  Binding the ids (`%{scope_boards: [_ | _] = ids}`) is allowed. That is how
  a list is narrowed to the token's boards (`MeController`, `WorkController`,
  MCP `whoami`), and nothing is refused.

  To refuse a confined token, call `Authorize.unconfined(conn, what)`, with a
  verb phrase or a named refusal kept in `Authorize`.
  """
  use ExUnit.Case, async: true

  @allowed ["lib/slipdock_web/controllers/api/authorize.ex", "lib/slipdock/access.ex"]

  @patterns [
    {~r/scope_boards:\s*\[\s*_\w*\s*\|\s*_\w*\s*\](?!\s*=\s*\w)/,
     "a confined token matched without narrowing to its ids"},
    {~r/scope_boards\s*(?:!=|==|===|!==)\s*\[\]/, "scope_boards compared with []"},
    {~r/\[\]\s*(?:!=|==|===|!==)\s*[\w.\[\]:]*scope_boards/, "scope_boards compared with []"},
    {~r/Enum\.empty\?\(\s*[\w.\[\]:]*scope_boards/, "Enum.empty? on scope_boards"}
  ]

  @doc false
  # `{line number, line, why}` for each line of `source` that tells a confined
  # token apart to refuse it; comments are skipped.
  def hand_rolled(source) do
    lines = source |> String.split("\n") |> Enum.with_index(1)

    for {line, n} <- lines, not comment?(line) do
      {n, line, Enum.find_value(@patterns, fn {re, why} -> line =~ re && why end)}
    end
    |> Enum.filter(fn {_, _, why} -> why end)
  end

  defp comment?(line), do: line |> String.trim_leading() |> String.starts_with?("#")

  test "no module refuses a confined token except through Authorize.unconfined/2" do
    hits =
      for path <- Path.wildcard("lib/**/*.{ex,exs}"),
          path not in @allowed,
          {n, line, why} <- hand_rolled(File.read!(path)) do
        "#{path}:#{n}: #{why}: #{String.trim(line)}"
      end

    assert hits == [],
           "Refuse a token confined to some boards with " <>
             "SlipdockWeb.API.Authorize.unconfined/2 (MOD-1, #3362), not by hand:\n\n" <>
             Enum.join(hits, "\n")
  end

  test "the files it allows are still where it looks" do
    for path <- @allowed, do: assert(File.exists?(path), "#{path} moved; update @allowed")
  end

  describe "hand_rolled/1" do
    test "catches the shapes the five copies had" do
      for source <- [
            "  defp unscoped(%{scope_boards: [_ | _]}),",
            "      %{scope_boards: [_ | _]} ->",
            "  defp whole_account(%{scope_boards: [_|_]}), do: {:error, \"no\"}",
            "    if token.scope_boards != [], do: {:error, :forbidden, \"no\"}",
            "    if [] != conn.assigns.api_token.scope_boards, do: :error",
            "    unless Enum.empty?(token.scope_boards), do: :error"
          ] do
        assert [{1, _, _}] = hand_rolled(source), "missed: #{source}"
      end
    end

    test "lets a list narrowed to the token's boards through" do
      for source <- [
            "  defp roots(%{scope_boards: [_ | _] = ids}), do: ids",
            "  defp token_roots(%{scope_boards: [_ | _]=ids}), do: ids",
            "       token: %{boards: token.scope_boards || []},",
            "          scope_boards: opts[:scope_boards] || [],",
            "  # a `%{scope_boards: [_ | _]}` token is refused by Authorize"
          ] do
        assert hand_rolled(source) == [], "flagged: #{source}"
      end
    end
  end
end

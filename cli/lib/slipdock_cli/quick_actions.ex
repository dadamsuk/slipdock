defmodule SlipdockCLI.QuickActions do
  @moduledoc false

  # Quick actions (#4527): the buttons on a board's cards. The board's list,
  # adding, editing and removing are its owner's; a card's buttons, and
  # running one, are for whoever can change the card.

  import SlipdockCLI.Util

  alias SlipdockCLI.{Automations, HTTP}
  alias SlipdockCLI.Render

  @commands ~w(quick-actions new-quick-action set-quick-action delete-quick-action run-quick-action)

  @doc "The command names this module answers to; `SlipdockCLI` routes on it."
  def commands, do: @commands

  def run("quick-actions", [ref], o) do
    HTTP.get("/boards/#{enc(ref)}/quick-actions")
    |> out(o, &list(&1["quick_actions"], "this board has no quick actions"))
  end

  def run("new-quick-action", [ref, label | words], o) do
    body =
      compact(%{
        "label" => label,
        "source" => nonblank(Enum.join(words, " ")),
        "spec" => o[:spec] && Automations.spec_json(o[:spec]),
        "columns" => nonempty(Keyword.get_values(o, :column)),
        "close_after" => o[:close_after]
      })

    unless body["source"] || body["spec"],
      do:
        fail(
          "say what the button does in words, or pass --spec " <>
            "(its conditions and actions, see `slipdock automation-help`)"
        )

    HTTP.post("/boards/#{enc(ref)}/quick-actions", body)
    |> out(o, fn r ->
      q = r["quick_action"]
      IO.puts("added quick action ##{q["id"]}: #{q["label"]}")
      IO.puts(Render.dim(q["summary"]))
    end)
  end

  def run("set-quick-action", [ref, action], o) do
    body =
      compact(%{
        "label" => o[:label],
        "source" => stdin_arg(o[:text], "--text"),
        "spec" => o[:spec] && Automations.spec_json(o[:spec]),
        "columns" => columns(o),
        "close_after" => o[:close_after]
      })

    if body == %{},
      do:
        fail(
          "nothing to change: pass --label, --text, --spec, --column, --every-list " <>
            "or --close-after/--no-close-after"
        )

    HTTP.patch("/boards/#{enc(ref)}/quick-actions/#{enc(action)}", body)
    |> out(o, fn r ->
      q = r["quick_action"]
      IO.puts("##{q["id"]} #{q["label"]}")
      IO.puts(Render.dim(q["summary"]))
    end)
  end

  def run("delete-quick-action", [ref, action], o) do
    HTTP.delete("/boards/#{enc(ref)}/quick-actions/#{enc(action)}")
    |> out(o, fn _ -> IO.puts("deleted quick action #{action}") end)
  end

  # With no action, the buttons the card shows, so you can see what to run.
  def run("run-quick-action", [card], o) do
    HTTP.get("/cards/#{enc(card)}/quick-actions")
    |> out(o, &list(&1["quick_actions"], "card ##{card} shows no quick actions"))
  end

  def run("run-quick-action", [card, action], o) do
    HTTP.post("/cards/#{enc(card)}/quick-actions/#{enc(action)}/run", %{})
    |> out(o, &ran(&1, card))
  end

  def run(cmd, _args, _o), do: bad_usage(cmd)

  ## Rendering ------------------------------------------------------------------

  defp list([], empty), do: IO.puts(empty)

  defp list(actions, _empty) do
    Enum.each(actions, fn q ->
      lists = if Enum.member?([nil, []], q["column_ids"]), do: "every list", else: "some lists"
      close = if q["close_after"], do: " · closes the card", else: ""
      IO.puts("##{q["id"]}  #{Render.bold(q["label"])}  " <> Render.dim(lists <> close))
      IO.puts("     " <> Render.dim(q["summary"] || ""))
    end)
  end

  defp ran(%{"ran" => false} = r, card),
    do: IO.puts("“#{r["quick_action"]["label"]}” did nothing on ##{card}: #{r["reason"]}")

  defp ran(r, card) do
    label = r["quick_action"]["label"]

    IO.puts(
      if r["ok"],
        do: "ran “#{label}” on ##{card}",
        else: "ran “#{label}” on ##{card}, but not all of it worked"
    )

    Enum.each(r["results"] || [], fn line ->
      IO.puts("  " <> if(line["ok"], do: "✓ ", else: "✗ ") <> line["message"])
    end)
  end

  ## Helpers --------------------------------------------------------------------

  # --column (repeatable) names the lists; --every-list goes back to all of them.
  defp columns(o) do
    case {o[:every_list], Keyword.get_values(o, :column)} do
      {true, _} -> []
      {_, []} -> nil
      {_, lists} -> lists
    end
  end
end

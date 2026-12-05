defmodule SlipdockWeb.JobCardLinksTest do
  @moduledoc ~S"""
  A runner job's card is linked through `SlipdockWeb.JobComponents` (#3667).

  Not every job has a card (a release job, a probe, a memory pool's job), and
  a link built by hand as `cards/#{job.card_id}` crashed the Visualise page
  on one (#3666). So the web layer builds no `cards/#{…card_id}` path or URL
  of its own, and none from a job's card either: the page uses
  `<JobComponents.job_subject>`, a door `JobComponents.job_card_url/2`.

  The links listed below are to the card of something that always has one
  (an alert, a link, the overseer's card row), not a job's.
  """
  use ExUnit.Case, async: true

  @root "lib/slipdock_web"
  @home "lib/slipdock_web/components/job_components.ex"

  # {path, the interpolated expression}: not a job's card.
  @allowed [
    # An alert on a card: an alert with no card shows no link.
    {"lib/slipdock_web/components/layouts.ex", "alert.card_id"},
    {"lib/slipdock_web/controllers/api/json.ex", "a.card_id"},
    # The overseer's card rows, built from the card itself.
    {"lib/slipdock_web/live/board_live/overseer_component.ex", "c.card_id"},
    # A wiki link to a card.
    {"lib/slipdock_web/live/wiki_live/page_view.ex", "link.target_card_id"}
  ]

  # `cards/#{<anything>card_id}`, or `cards/#{<a job's …>}`.
  @link ~r/cards\/#\{([^}]*card_id|[^}]*\bjob\b[^}]*)\}/

  @doc false
  def hand_built(source) do
    source
    |> String.split("\n")
    |> Enum.with_index(1)
    |> Enum.flat_map(fn {line, n} ->
      for [_, expr] <- Regex.scan(@link, line), do: {n, expr}
    end)
  end

  defp hits do
    for path <- Path.wildcard(Path.join(@root, "**/*.{ex,heex}")),
        path != @home,
        {n, expr} <- hand_built(File.read!(path)),
        do: {path, n, expr}
  end

  test "no job card link is built by hand" do
    stray =
      for {path, n, expr} <- hits(),
          {path, expr} not in @allowed,
          do: "#{path}:#{n}: cards/\#{#{expr}}"

    assert stray == [],
           "Link a runner job to its card with <JobComponents.job_subject job={…}> " <>
             "(or JobComponents.job_card_url/2 for a URL): a release job or a probe " <>
             "has no card (#3666, #3667).\n" <> Enum.join(stray, "\n")
  end

  test "every allowed link is still there" do
    found = MapSet.new(hits(), fn {path, _, expr} -> {path, expr} end)
    stale = Enum.reject(@allowed, &MapSet.member?(found, &1))
    assert stale == [], "Drop these from @allowed: #{inspect(stale)}"
  end

  test "the scan finds a hand-built job card link" do
    assert [{2, "j.card_id"}] =
             hand_built(~S'''
             <.link
               navigate={~p"/boards/#{j.board_id}/cards/#{j.card_id}"}
             ''')

    assert [{1, "job.card.id"}] =
             hand_built(~S'<.link navigate={~p"/boards/#{b}/cards/#{job.card.id}"}>')

    assert [{1, "@r.current.card_id"}] =
             hand_built(~S'"#{base}/boards/#{@r.current.board_id}/cards/#{@r.current.card_id}"')

    assert hand_built(~S'<.link navigate={~p"/boards/#{card.board_id}/cards/#{card.id}"}>') ==
             []
  end
end

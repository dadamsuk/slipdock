defmodule SlipdockWeb.MCP.Tools.GetCard do
  @moduledoc "One card in full: handoff, description, checklist, comments, dependencies and docs."
  @behaviour SlipdockWeb.MCP.Tool

  alias Slipdock.{Actor, Boards}
  alias Slipdock.Runners.ReadMark
  alias SlipdockWeb.API.Authorize
  alias SlipdockWeb.API.JSON, as: V
  alias SlipdockWeb.MCP.Args

  @impl true
  def name, do: "get_card"

  @impl true
  def title, do: "Get a card"

  @impl true
  def description,
    do:
      "A card in full: its handoff (where it was left: read it first; when finished, its outcome), " <>
        "description, checklist, comments, dependencies, subcards, wiki pages, wait (on a " <>
        "person), rejection (the rework's brief) and waiting_on_me."

  @impl true
  def input_schema do
    %{
      type: "object",
      properties: %{
        card: %{type: "integer", description: "The card's number, e.g. 129."},
        timeline: %{
          type: "boolean",
          description: "Also return its timeline: how long it sat in each list, waits, jobs."
        },
        waits: %{
          type: "boolean",
          description: "Also return every question it has asked, with the answers (newest first)."
        },
        include: %{
          type: "array",
          items: %{type: "string", enum: ["shipping"]},
          description:
            "Parts a runner job's own read leaves out: \"shipping\" for its instructions, " <>
              "which the job's prompt already carries."
        }
      },
      required: ["card"],
      additionalProperties: false
    }
  end

  @impl true
  def read_only?, do: true

  @impl true
  def call(args, context) do
    auth = Args.auth(context)

    with {:ok, id} <- Args.id(args, "card"),
         {:ok, card} <- fetch(id),
         :ok <- Args.refusal(Authorize.card(auth, card, :read)) do
      job_id = Actor.current().job_id

      case ReadMark.quarantined_job(card, job_id, context.user) do
        nil ->
          full(auth, card, job_id, args, context)

        # Its own card, under a job its claim quoted (#3535), as REST does.
        job ->
          {:ok,
           card
           |> Boards.with_state()
           |> V.quarantined_card(job)
           |> Map.put(:url, url(card, context.base_url))}
      end
    end
  end

  defp full(auth, card, job_id, args, context) do
    # A read under a runner job (#3520), as `GET /api/cards/:id` does.
    {card, as_at} = ReadMark.read_card_as(card, job_id, context.user)
    docs = card |> Slipdock.Wiki.pages_for_card(context.user) |> Enum.map(&doc/1)
    zone = Slipdock.Timezones.of(context.user)

    {:ok,
     auth
     |> Authorize.visible(Boards.with_state(card))
     |> V.card()
     |> Map.put(:docs, docs)
     |> Map.put(:wait, V.wait(Boards.Waits.current_wait(card)))
     |> Map.put(:last_wait, V.wait(Boards.Waits.last_wait(card)))
     |> Map.put(:url, url(card, context.base_url))
     |> Map.put(:rejection, Slipdock.Verified.rejection(card))
     |> V.put_delivery(card, zone)
     |> V.put_outcome(card, zone)
     |> V.put_lead_time(card)
     |> V.put_shipping(card)
     |> trim_shipping(card, job_id, context.user, args["include"])
     |> V.put_findings(card)
     |> V.put_copied_from(card, context.user)
     |> V.put_authors(card)
     |> V.put_incidents(card, context.user, context[:token])
     |> V.put_handbook(card, context.user, context[:token])
     |> Map.put(:waiting_on_me, SlipdockWeb.API.WaitingJSON.for_card(context.user, card))
     |> put_timeline(card, args["timeline"] == true)
     |> put_waits(card, args["waits"] == true)
     |> ReadMark.put_as_at_claim(as_at)}
  end

  # Under a runner job for this card, the job's prompt already carries the
  # shipping instructions, word for word (#3177): leave them out of the read
  # unless `include` asks for them. Any other read keeps them.
  defp trim_shipping(%{shipping: shipping} = map, card, job_id, user, include) do
    with false <- is_list(include) and Enum.member?(include, "shipping"),
         %{card_id: card_id} when card_id == card.id <- ReadMark.reading_job(job_id, user) do
      Map.put(map, :shipping, Map.delete(shipping, :instructions))
    else
      _ -> map
    end
  end

  defp trim_shipping(map, _card, _job_id, _user, _include), do: map

  # Only when asked: most reads want the brief, not the history (#1131).
  defp put_timeline(map, card, true),
    do: Map.put(map, :timeline, V.timeline(Slipdock.CardTimeline.for_card(card)))

  defp put_timeline(map, _card, _), do: map

  # Every wait, asked and answered (#1220), only when asked for.
  defp put_waits(map, card, true),
    do: Map.put(map, :waits, Enum.map(Boards.Waits.list_waits(card), &V.wait/1))

  defp put_waits(map, _card, _), do: map

  @doc "A wiki page about a card, as a card's `docs` lists it."
  def doc(link), do: %{code: link.page.code, title: link.page.title, pinned: link.pinned}

  @doc "Where the card opens in the web app."
  def url(card, base_url), do: base_url <> "/boards/#{card.board_id}/cards/#{card.id}"

  defp fetch(id) do
    case Boards.Cards.get_card(id) do
      nil -> {:error, "no card you can see matches that"}
      card -> {:ok, card}
    end
  end
end

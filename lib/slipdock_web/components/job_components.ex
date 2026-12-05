defmodule SlipdockWeb.JobComponents do
  @moduledoc ~S"""
  A runner job's subject: the card it works on, or its kind when it has none
  (#3667).

  Not every job has a card: a release job (#2835), a probe (#2580) and a
  memory pool's job (#4379) don't. A link built by hand as
  `~p"/boards/#{job.board_id}/cards/#{job.card_id}"` crashes the page on one
  of those (`cannot convert nil to param`, #3666), or names a card URL that
  isn't one. So every page links a job to its card through `job_subject/1`,
  and every door that hands out the card's URL through `job_card_url/2`;
  `test/slipdock_web/job_card_links_test.exs` fails on a new hand-built one.
  """
  use SlipdockWeb, :html

  @doc """
  The path of the job's card, or nil when the job has no card.

  Takes anything with `board_id` and `card_id`: a `Slipdock.Runners.Job`, or
  a row a page built from one.
  """
  def job_card_path(%{card_id: nil}), do: nil

  def job_card_path(%{board_id: board_id, card_id: card_id}),
    do: ~p"/boards/#{board_id}/cards/#{card_id}"

  @doc """
  The full URL of the job's card under `base_url`, or nil when the job has
  no card.
  """
  def job_card_url(job, base_url) do
    if path = job_card_path(job), do: base_url <> path
  end

  attr :job, :map,
    required: true,
    doc: "a job, or a row with its `board_id`, `card_id` and `kind`"

  attr :class, :string, default: nil, doc: "classes for the link and the kind alike"
  attr :link_class, :string, default: "link", doc: "classes for the link only"
  attr :none_class, :string, default: nil, doc: "classes for the kind only"
  attr :rest, :global, include: ~w(title)

  slot :inner_block, doc: "the link's text; `#<card id>` by default"
  slot :none, doc: "what a job with no card shows; `<kind> job` by default"

  @doc ~S"""
  The job's card as a link, or its kind when it has none.

      <.job_subject job={job}>#{job.card_id} {job.card.title}</.job_subject>
      <.job_subject job={job}>
        {job.title}
        <:none>{job.kind}, checking the runner</:none>
      </.job_subject>
  """
  def job_subject(assigns) do
    assigns = assign(assigns, :path, job_card_path(assigns.job))

    ~H"""
    <.link :if={@path} navigate={@path} class={[@class, @link_class]} {@rest}>
      <%= if @inner_block != [] do %>
        {render_slot(@inner_block)}
      <% else %>
        #{@job.card_id}
      <% end %>
    </.link>
    <span :if={is_nil(@path)} class={[@class, @none_class]} data-job-kind={@job.kind}>
      <%= if @none != [] do %>
        {render_slot(@none)}
      <% else %>
        {@job.kind} job
      <% end %>
    </span>
    """
  end
end

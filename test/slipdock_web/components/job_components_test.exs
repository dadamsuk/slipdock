defmodule SlipdockWeb.JobComponentsTest do
  use ExUnit.Case, async: true

  import Phoenix.Component
  import Phoenix.LiveViewTest

  alias SlipdockWeb.JobComponents

  @carded %{board_id: 3, card_id: 42, kind: "build"}
  @cardless %{board_id: 3, card_id: nil, kind: "release"}

  defp subject(assigns), do: render_component(&JobComponents.job_subject/1, assigns)

  describe "job_subject/1" do
    test "links a job with a card to that card" do
      html = subject(%{job: @carded})
      assert html =~ ~s(href="/boards/3/cards/42")
      assert html =~ "#42"
      refute html =~ "data-job-kind"
    end

    test "gives the link's text from the slot" do
      html =
        render_component(
          fn assigns ->
            ~H"""
            <JobComponents.job_subject job={@job} class="truncate" link_class="hover:underline">
              The card's title
              <:none>never shown</:none>
            </JobComponents.job_subject>
            """
          end,
          %{job: @carded}
        )

      assert html =~ "The card's title"
      assert html =~ ~s(class="truncate hover:underline")
      refute html =~ "never shown"
    end

    test "shows the kind of a job with no card, and no link (#3666)" do
      html = subject(%{job: @cardless})
      refute html =~ "href"
      assert html =~ ~s(data-job-kind="release")
      assert html =~ "release job"
    end

    test "a job with no card shows the none slot" do
      html =
        render_component(
          fn assigns ->
            ~H"""
            <JobComponents.job_subject job={@job} class="truncate" none_class="muted">
              never shown
              <:none>{@job.kind}, checking the runner</:none>
            </JobComponents.job_subject>
            """
          end,
          %{job: %{@cardless | kind: "probe"}}
        )

      assert html =~ "probe, checking the runner"
      assert html =~ ~s(class="truncate muted")
      refute html =~ "never shown"
    end
  end

  describe "job_card_path/1 and job_card_url/2" do
    test "the card's path and URL" do
      assert JobComponents.job_card_path(@carded) == "/boards/3/cards/42"

      assert JobComponents.job_card_url(@carded, "https://example.com") ==
               "https://example.com/boards/3/cards/42"
    end

    test "nil for a job with no card" do
      assert JobComponents.job_card_path(@cardless) == nil
      assert JobComponents.job_card_url(@cardless, "https://example.com") == nil
    end
  end

  describe "the API's job view" do
    test "gives the card's URL, or nil for a job with no card" do
      job = %Slipdock.Runners.Job{
        id: 1,
        board_id: 3,
        card_id: 42,
        kind: "claude",
        status: "done",
        card: nil
      }

      assert SlipdockWeb.API.JSON.job(job, true).card_url =~ ~r{^https?://.+/boards/3/cards/42$}

      assert SlipdockWeb.API.JSON.job(%{job | card_id: nil, kind: "release"}, true).card_url ==
               nil
    end
  end
end

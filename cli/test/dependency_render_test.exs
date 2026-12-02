defmodule SlipdockCLI.DependencyRenderTest do
  @moduledoc """
  `card` showing what a card waits on: a card on another board carries that
  board's code, and one on a board the reader can't see comes as the server
  hid it.
  """
  use ExUnit.Case, async: true

  import ExUnit.CaptureIO

  alias SlipdockCLI.Render

  defp card(blocked_by) do
    %{
      "id" => 12,
      "title" => "Waits",
      "board_id" => 3,
      "blocked" => true,
      "blocked_by" => blocked_by,
      "blocks" => [],
      "flags" => [],
      "tags" => [],
      "assignees" => [],
      "checklist" => %{"done" => 0, "total" => 0, "items" => []},
      "comments" => [],
      "attachments" => [],
      "urls" => [],
      "links" => []
    }
  end

  test "a blocker on the same board is shown without a board code" do
    out =
      capture_io(fn ->
        Render.card(
          card([
            %{
              "id" => 7,
              "title" => "Here",
              "board_id" => 3,
              "board" => "home",
              "completed" => false
            }
          ])
        )
      end)

    assert out =~ "#7 Here (open)"
    refute out =~ "home #7"
  end

  test "a blocker on another board is prefixed with its code" do
    out =
      capture_io(fn ->
        Render.card(
          card([
            %{
              "id" => 9,
              "title" => "There",
              "board_id" => 5,
              "board" => "plat",
              "completed" => true
            }
          ])
        )
      end)

    assert out =~ "plat #9 There (done)"
  end

  test "a hidden blocker shows only what the server sent" do
    out =
      capture_io(fn ->
        Render.card(
          card([
            %{
              "id" => 11,
              "title" => "A card you can't see",
              "board_id" => nil,
              "board" => nil,
              "hidden" => true,
              "completed" => false
            }
          ])
        )
      end)

    assert out =~ "#11 A card you can't see (open)"
  end

  test "a blocker awaiting verification on a push board reads as shipped, not open (#1661)" do
    blocker = %{
      "id" => 7,
      "title" => "Pending",
      "board_id" => 3,
      "completed" => false,
      "released" => true
    }

    out = capture_io(fn -> Render.card(card([blocker])) end)
    assert out =~ "#7 Pending (pending verification, shipped)"

    line =
      Render.card_line(
        Map.put(card([blocker, %{blocker | "id" => 8, "released" => false}]), "priority", "none"),
        false
      )

    assert line =~ "blocked-by:#8"
    refute line =~ "#7"
  end

  test "links show their direction, and the other card's board when it has one" do
    links = [
      %{
        "id" => 1,
        "kind" => "relates",
        "direction" => "out",
        "card" => %{"id" => 9, "title" => "There", "board" => "plat"}
      },
      %{
        "id" => 2,
        "kind" => "duplicates",
        "direction" => "in",
        "card" => %{"id" => 8, "title" => "Here"}
      }
    ]

    out = capture_io(fn -> Render.card(%{card([]) | "links" => links}) end)

    assert out =~ "relates → #9 There (plat) [link #1]; duplicates ← #8 Here [link #2]"
  end

  test "votes show only when there are some" do
    refute capture_io(fn -> Render.card(Map.put(card([]), "votes", 0)) end) =~ "Votes"
    assert capture_io(fn -> Render.card(Map.put(card([]), "votes", 2)) end) =~ "Votes"
  end

  test "the checklist shows only when it has items, ticking the done ones" do
    refute capture_io(fn -> Render.card(card([])) end) =~ "Checklist"

    items = [%{"id" => 4, "text" => "one", "done" => true}]
    checklist = %{"done" => 1, "total" => 1, "items" => items}
    out = capture_io(fn -> Render.card(%{card([]) | "checklist" => checklist}) end)

    assert out =~ "Checklist"
    assert out =~ "[x] one"
  end
end

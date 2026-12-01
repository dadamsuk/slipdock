defmodule SlipdockWeb.BoardDescriptionTest do
  @moduledoc """
  A board's description is Markdown (#4177): every view's toolbar has a
  Description button that shows the whole of it rendered, and everywhere
  else that shows it in passing shows only its first line, as plain words.
  """
  use SlipdockWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Slipdock.Fixtures

  alias Slipdock.Boards.Board

  @description """
  ## About **this** board

  It tracks the *release* work.

  - first point
  - [a link](https://example.com/docs)

  <script>alert(1)</script>
  """

  describe "Board.summary/1" do
    test "is the first line with text on it, without its Markdown marks" do
      assert Board.summary(%Board{description: @description}) == "About this board"
      assert Board.summary("\n\n  *Plan* the `v2` launch\nsecond line") == "Plan the v2 launch"
      assert Board.summary("[Docs](https://example.com) for it") == "Docs for it"
    end

    test "skips lines that show no words, such as a rule or an empty item" do
      assert Board.summary("---\n- \nReal words") == "Real words"
    end

    test "is nil without text" do
      assert Board.summary(%Board{description: nil}) == nil
      assert Board.summary("") == nil
      assert Board.summary("  \n\n ") == nil
    end
  end

  describe "the toolbar's Description button" do
    for {mode, suffix} <- [
          {:board, ""},
          {:swimlanes, "swimlanes"},
          {:table, "table"},
          {:timeline, "timeline"},
          {:calendar, "calendar"},
          {:outline, "outline"},
          {:narrative, "narrative"},
          {:prioritise, "prioritise"}
        ] do
      test "#{mode}: shows the whole description rendered as Markdown", %{conn: conn, user: user} do
        board =
          board_fixture(%{"name" => "Described", "description" => @description}, owner: user)

        {:ok, view, _} = live(conn, at(board, unquote(suffix)))

        assert has_element?(
                 view,
                 "[data-tb=description] #board-description-toggle",
                 "Description"
               )

        assert has_element?(view, "#board-description h2", "About this board")
        assert has_element?(view, "#board-description h2 strong", "this")
        assert has_element?(view, "#board-description em", "release")
        assert has_element?(view, "#board-description li", "first point")

        assert has_element?(
                 view,
                 ~s(#board-description a[href="https://example.com/docs"]),
                 "a link"
               )

        # Raw HTML is shown as typed, not run.
        refute has_element?(view, "#board-description script")
        assert render(element(view, "#board-description")) =~ "&lt;script&gt;"
      end

      test "#{mode}: is not there when the board has no description", %{conn: conn, user: user} do
        board = board_fixture(%{"name" => "Bare"}, owner: user)
        {:ok, view, _} = live(conn, at(board, unquote(suffix)))

        refute has_element?(view, "#board-description-toggle")
        refute has_element?(view, "[data-tb=description]")
      end
    end

    test "a description of only blank lines gets no button", %{conn: conn, user: user} do
      board = board_fixture(%{"name" => "Blank", "description" => "\n\n"}, owner: user)
      {:ok, view, _} = live(conn, ~p"/boards/#{board}")

      refute has_element?(view, "#board-description-toggle")
    end

    test "opens as wide as the screen, not a narrow popover (#4256)", %{conn: conn, user: user} do
      board = board_fixture(%{"name" => "Wide", "description" => @description}, owner: user)
      {:ok, view, _} = live(conn, ~p"/boards/#{board}")

      [class] =
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#board-description")
        |> LazyHTML.attribute("class")

      classes = String.split(class)
      assert "w-[calc(100vw-2rem)]" in classes
      refute Enum.any?(classes, &String.contains?(&1, "36rem"))
      # The hook that holds it inside the screen is still on its menu.
      assert has_element?(view, ~s(#board-description-menu[phx-hook="DropdownAlign"]))
    end

    test "the settings' Description box is deep (#4256)", %{conn: conn, user: user} do
      board = board_fixture(%{"name" => "Deep"}, owner: user)
      {:ok, view, _} = live(conn, ~p"/boards/#{board}/settings")

      assert has_element?(view, ~s(textarea[name="board[description]"][rows="16"].resize-y))
    end

    test "sits right of Display", %{conn: conn, user: user} do
      board = board_fixture(%{"name" => "Order", "description" => "Hello"}, owner: user)
      {:ok, view, _} = live(conn, ~p"/boards/#{board}")

      parts =
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#board-toolbar [data-tb]")
        |> LazyHTML.attribute("data-tb")

      assert Enum.drop_while(parts, &(&1 != "display")) |> Enum.take(2) == ~w(display description)
    end
  end

  describe "where it is shown in passing" do
    test "the board name's tooltip has only the first line", %{conn: conn, user: user} do
      board = board_fixture(%{"name" => "Tip", "description" => @description}, owner: user)
      {:ok, view, _} = live(conn, ~p"/boards/#{board}")

      [title] =
        view
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("#board-name")
        |> LazyHTML.attribute("title")

      assert title =~ "About this board"
      refute title =~ "##"
      refute title =~ "release"
    end

    test "the boards page shows only the first line, in both layouts", %{conn: conn, user: user} do
      board = board_fixture(%{"name" => "Listed", "description" => @description}, owner: user)
      {:ok, view, html} = live(conn, ~p"/")

      assert has_element?(view, "#board-#{board.id}", "About this board")
      refute html =~ "release"
      refute html =~ "## About"

      html = view |> element("button[phx-value-layout=compact]") |> render_click()
      assert has_element?(view, "#board-#{board.id}", "About this board")
      refute html =~ "release"
      refute html =~ "## About"
    end
  end

  defp at(board, ""), do: ~p"/boards/#{board}"
  defp at(board, suffix), do: "/boards/#{board.id}/#{suffix}"
end

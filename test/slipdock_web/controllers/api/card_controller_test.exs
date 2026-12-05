defmodule SlipdockWeb.API.CardControllerTest do
  @moduledoc """
  `SlipdockWeb.API.CardController` where agents and the CLI trip: the
  refusals. A read-only token, a token confined to other boards, a card or a
  row that is not there, a value that does not parse, and the 402 that means
  stop rather than try again — each has to come back as the answer a caller
  can act on, never a 500 and never a quiet success.

  The happy paths of the smaller endpoints (comments, links, status updates,
  checklist items) are here too, as the ground the refusals stand on.
  """
  use SlipdockWeb.ConnCase, async: true

  import Slipdock.Fixtures

  alias Slipdock.{Accounts, Boards}

  setup %{conn: conn, user: user} do
    board = board_fixture(%{"name" => "Cards API", "code" => "cardsapi"}, owner: user)
    [todo, doing | _] = board.columns
    card = card_fixture(todo, %{"title" => "First"})
    other = card_fixture(todo, %{"title" => "Second"})

    %{
      conn: put_req_header(conn, "accept", "application/json"),
      board: board,
      todo: todo,
      doing: doing,
      card: card,
      other: other
    }
  end

  defp with_token(user, opts) do
    {token, _} = Accounts.create_api_token(user, "agent", opts)

    build_conn()
    |> put_req_header("authorization", "Bearer " <> token)
    |> put_req_header("accept", "application/json")
  end

  describe "a card that is not there" do
    test "is a 404 by number, and by something that is not a number", %{conn: conn} do
      for id <- ["999999999", "abc"] do
        assert %{"error" => "card not found"} =
                 conn |> get("/api/cards/#{id}") |> json_response(404)

        assert %{"error" => "card not found"} =
                 conn |> patch("/api/cards/#{id}", %{title: "x"}) |> json_response(404)
      end
    end

    test "a link to one is a 404, and nothing is linked", %{conn: conn, card: card} do
      assert %{"error" => "card not found"} =
               conn
               |> post("/api/cards/#{card.id}/links", %{to: 999_999_999, kind: "relates"})
               |> json_response(404)

      assert Boards.Cards.get_card!(card.id).links_out == []
    end
  end

  describe "a read-only token" do
    test "reads a card but cannot comment, archive or delete it", %{user: user, card: card} do
      conn = with_token(user, scope: "read")

      assert %{"card" => %{"title" => "First"}} =
               conn |> get("/api/cards/#{card.id}") |> json_response(200)

      assert conn |> post("/api/cards/#{card.id}/comments", %{body: "hi"}) |> json_response(403)
      assert conn |> post("/api/cards/#{card.id}/archive") |> json_response(403)

      assert %{"error" => error} = conn |> delete("/api/cards/#{card.id}") |> json_response(403)
      assert error =~ "read-only"

      card = Boards.Cards.get_card!(card.id)
      assert card.comments == []
      assert card.archived_at == nil
    end
  end

  describe "a token confined to another board" do
    setup %{user: user} do
      elsewhere = board_fixture(%{"name" => "Elsewhere"}, owner: user)
      %{scoped: with_token(user, scope_boards: [elsewhere.id])}
    end

    test "cannot read or edit a card outside it, and says the scope is why", %{
      scoped: conn,
      card: card
    } do
      assert %{"error" => error} = conn |> get("/api/cards/#{card.id}") |> json_response(403)
      assert error =~ "scope"

      assert %{"error" => error} =
               conn |> patch("/api/cards/#{card.id}", %{title: "Moved"}) |> json_response(403)

      assert error =~ "scope"
      assert Boards.Cards.get_card!(card.id).title == "First"
    end

    test "cannot list or add cards on a board outside it", %{scoped: conn, board: board} do
      assert conn |> get("/api/boards/cardsapi/cards") |> json_response(403)
      assert conn |> post("/api/boards/cardsapi/cards", %{title: "Sneaky"}) |> json_response(403)
      refute Enum.any?(Boards.Cards.list_cards(board), &(&1.title == "Sneaky"))
    end
  end

  describe "creating an archived card" do
    test "archived: true files it away at once, and the reply says so", %{
      conn: conn,
      board: board
    } do
      card =
        conn
        |> post("/api/boards/cardsapi/cards", %{title: "Old notes", archived: true})
        |> json_response(201)
        |> Map.fetch!("card")

      assert card["archived_at"]
      refute Enum.any?(Boards.Cards.list_cards(board), &(&1.id == card["id"]))

      assert Enum.any?(
               Boards.Cards.list_cards(board, %{"archived" => "true"}),
               &(&1.id == card["id"])
             )
    end

    test "the string \"true\" counts, and \"false\" or leaving it off makes a live card", %{
      conn: conn
    } do
      archived =
        conn
        |> post("/api/boards/cardsapi/cards", %{title: "A", archived: "true"})
        |> json_response(201)

      assert archived["card"]["archived_at"]

      for body <- [%{title: "B", archived: "false"}, %{title: "C"}] do
        live = conn |> post("/api/boards/cardsapi/cards", body) |> json_response(201)
        refute live["card"]["archived_at"]
      end
    end

    test "anything else is a 422, and no card is made", %{conn: conn} do
      assert %{"error" => error} =
               conn
               |> post("/api/boards/cardsapi/cards", %{title: "Odd", archived: "soon"})
               |> json_response(422)

      assert error =~ "archived"
      refute Slipdock.Repo.get_by(Boards.Card, title: "Odd")
    end
  end

  describe "creating with a field it doesn't take" do
    test "a misspelt field is a 422 naming it and what is taken, and no card is made", %{
      conn: conn
    } do
      assert %{"error" => error} =
               conn
               |> post("/api/boards/cardsapi/cards", %{title: "Typo", archved: true})
               |> json_response(422)

      # not a doc: the API's error
      assert error =~ ~s(a new card has no field "archved")
      assert error =~ "archived"
      refute Slipdock.Repo.get_by(Boards.Card, title: "Typo")
    end

    test "several unknown fields are all named", %{conn: conn} do
      assert %{"error" => error} =
               conn
               |> post("/api/boards/cardsapi/cards", %{title: "Two", colour: "red", owner: "me"})
               |> json_response(422)

      assert error =~ ~s(has no fields "colour", "owner")
      refute Slipdock.Repo.get_by(Boards.Card, title: "Two")
    end

    test "the fields the CLI sends are all taken", %{conn: conn, board: board} do
      tag_fixture(board, "bug")

      body = %{
        title: "Everything",
        column: "To Do",
        description: "brief",
        priority: "high",
        flags: ["review"],
        tags: ["bug"],
        start_date: "2026-10-01",
        due_date: "2026-10-30",
        percent_complete: 10,
        time_spent: "1h",
        time_estimate: "2h",
        time_unit: "hours",
        color: "red",
        assignees: ["me"],
        archived: false
      }

      card = conn |> post("/api/boards/cardsapi/cards", body) |> json_response(201)
      assert card["card"]["title"] == "Everything"
    end
  end

  # A planned card in one write (#1757): the bar and paths go through the
  # same checks as on an update, and the bar doesn't lock until work starts.
  describe "creating with its bar and paths" do
    test "both land in the one create", %{conn: conn} do
      card =
        conn
        |> post("/api/boards/cardsapi/cards", %{
          title: "Planned",
          bar: "  The API takes both; tests for each.  ",
          paths: "lib/x/**,docs/{a,b}.md"
        })
        |> json_response(201)
        |> Map.fetch!("card")

      assert card["bar"] == "The API takes both; tests for each."
      assert card["paths"] == ["lib/x/**", "docs/{a,b}.md"]
      refute card["bar_locked_at"]

      saved = Boards.Cards.get_card!(card["id"])
      assert saved.paths == ["lib/x/**", "docs/{a,b}.md"]
      assert saved.bar_locked_at == nil
    end

    test "each alone, paths as a list too", %{conn: conn} do
      bar =
        conn
        |> post("/api/boards/cardsapi/cards", %{title: "Bar only", bar: "Done when shipped."})
        |> json_response(201)
        |> Map.fetch!("card")

      assert bar["bar"] == "Done when shipped."
      refute Map.has_key?(bar, "paths")

      paths =
        conn
        |> post("/api/boards/cardsapi/cards", %{title: "Paths only", paths: ["lib/y.ex"]})
        |> json_response(201)
        |> Map.fetch!("card")

      assert paths["paths"] == ["lib/y.ex"]
      refute Map.has_key?(paths, "bar")
    end

    test "a bar over 4,000 characters is a 422, and no card is made", %{conn: conn} do
      too_long = String.duplicate("a", Boards.Card.bar_length() + 1)

      assert %{"details" => %{"bar" => [message]}} =
               conn
               |> post("/api/boards/cardsapi/cards", %{title: "Long bar", bar: too_long})
               |> json_response(422)

      assert message =~ "4000"
      refute Slipdock.Repo.get_by(Boards.Card, title: "Long bar")

      at_limit = String.duplicate("a", Boards.Card.bar_length())

      assert conn
             |> post("/api/boards/cardsapi/cards", %{title: "Full bar", bar: at_limit})
             |> json_response(201)
    end

    test "paths that aren't relative globs are a 422 as on update, and no card is made", %{
      conn: conn
    } do
      for {paths, words} <- [
            {"/etc/passwd", "relative"},
            {"lib/../secret", ".."},
            {"lib/{a,b.ex", "braces"}
          ] do
        assert %{"details" => %{"paths" => [message]}} =
                 conn
                 |> post("/api/boards/cardsapi/cards", %{
                   title: "Bad paths",
                   bar: "fine",
                   paths: paths
                 })
                 |> json_response(422)

        assert message =~ words, paths
      end

      refute Slipdock.Repo.get_by(Boards.Card, title: "Bad paths")
    end

    test "on a board that asks for bars, an agent's bar is not locked at creation", %{
      user: user,
      board: board
    } do
      {:ok, _} = Boards.update_board(board, %{"bar_required" => true})
      agent = with_token(user, [])

      card =
        agent
        |> post("/api/boards/cardsapi/cards", %{title: "Agent planned", bar: "First bar"})
        |> json_response(201)
        |> Map.fetch!("card")

      refute card["bar_locked_at"]

      # Still the agent's to change, as any bar is before work starts.
      changed =
        agent
        |> patch("/api/cards/#{card["id"]}", %{bar: "Second bar"})
        |> json_response(200)

      assert changed["card"]["bar"] == "Second bar"
    end

    test "the guide and agents.md say a card can be made with them", %{user: user, board: board} do
      {:ok, _} = Boards.update_board(board, %{"bar_required" => true})
      squash = &String.replace(&1, ~r/\s+/, " ")

      {token, _} = Accounts.create_api_token(user, "reader")

      guide =
        build_conn()
        |> put_req_header("authorization", "Bearer " <> token)
        |> get("/api/guide")
        |> response(200)
        |> squash.()

      assert guide =~ "`bar` and `paths` on `POST /api/boards/:board/cards` and `create_card`"
      assert guide =~ ~s(`slipdock add --bar TEXT --paths "a/**"`)

      agents = "docs/agents.md" |> File.read!() |> squash.()
      assert agents =~ "`create_card` and `slipdock add` take `bar` and `paths`"
    end
  end

  describe "editing" do
    test "tags: set by one name, added, removed, and an unknown one refused", %{
      conn: conn,
      board: board,
      card: card
    } do
      tag_fixture(board, "bug")
      tag_fixture(board, "ux")

      assert %{"card" => %{"tags" => ["bug"]}} =
               conn |> patch("/api/cards/#{card.id}", %{tags: "bug"}) |> json_response(200)

      assert %{"card" => %{"tags" => tags}} =
               conn
               |> patch("/api/cards/#{card.id}", %{add_tags: ["ux", "bug"], remove_tags: []})
               |> json_response(200)

      assert Enum.sort(tags) == ["bug", "ux"]

      assert %{"card" => %{"tags" => ["ux"]}} =
               conn
               |> patch("/api/cards/#{card.id}", %{remove_tags: ["bug"]})
               |> json_response(200)

      assert %{"error" => error} =
               conn |> patch("/api/cards/#{card.id}", %{add_tags: ["nope"]}) |> json_response(422)

      # not a doc: the API's own error
      assert error =~ ~r/^no tag "nope" on board \S+; its tags are: bug, ux$/

      assert Enum.map(Boards.Cards.get_card!(card.id).tags, & &1.name) == ["ux"]
    end

    test "flags are added and removed without restating the rest", %{conn: conn, card: card} do
      assert %{"card" => %{"flags" => flags}} =
               conn
               |> patch("/api/cards/#{card.id}", %{add_flags: ["blocked", "review"]})
               |> json_response(200)

      assert Enum.sort(flags) == ["blocked", "review"]

      assert %{"card" => %{"flags" => ["review"]}} =
               conn
               |> patch("/api/cards/#{card.id}", %{remove_flags: "blocked"})
               |> json_response(200)
    end

    test "column moves the card, and an unknown one is a 404 with nothing changed", %{
      conn: conn,
      card: card,
      doing: doing
    } do
      assert %{"card" => %{"column_id" => column_id}} =
               conn
               |> patch("/api/cards/#{card.id}", %{column: doing.name})
               |> json_response(200)

      assert column_id == doing.id

      # The same list again is not a move.
      assert conn |> patch("/api/cards/#{card.id}", %{column: doing.name}) |> json_response(200)

      assert %{"error" => error} =
               conn
               |> patch("/api/cards/#{card.id}", %{column: "Nowhere"})
               |> json_response(404)

      assert error =~ "Nowhere"
      assert Boards.Cards.get_card!(card.id).column_id == doing.id
    end

    test "fields: an unknown field is a 404 and a non-object is a 422", %{
      conn: conn,
      board: board,
      card: card
    } do
      {:ok, _} = Slipdock.Fields.create_field(board, %{"name" => "Effort", "kind" => "number"})

      assert %{"error" => "field size not found"} =
               conn
               |> patch("/api/cards/#{card.id}", %{fields: %{"size" => 3}})
               |> json_response(404)

      assert %{"error" => "fields must be an object"} =
               conn
               |> patch("/api/cards/#{card.id}", %{fields: "effort=3"})
               |> json_response(422)

      assert %{"error" => _} =
               conn
               |> patch("/api/cards/#{card.id}", %{fields: %{"effort" => "lots"}})
               |> json_response(422)
    end

    test "remove_assignees names only people already on the card", %{conn: conn, card: card} do
      assert %{"card" => %{"assignees" => [_]}} =
               conn |> patch("/api/cards/#{card.id}", %{assignee: "me"}) |> json_response(200)

      assert %{"error" => "user nobody@example.com not found"} =
               conn
               |> patch("/api/cards/#{card.id}", %{remove_assignees: "nobody@example.com"})
               |> json_response(404)

      assert %{"card" => %{"assignees" => []}} =
               conn
               |> patch("/api/cards/#{card.id}", %{remove_assignees: ["me"]})
               |> json_response(200)
    end
  end

  describe "moving within the board" do
    defp order(column) do
      import Ecto.Query

      Slipdock.Repo.all(
        from(c in Boards.Card,
          where: c.column_id == ^column.id,
          order_by: c.position,
          select: c.title
        )
      )
    end

    # #3185: one cast for REST and MCP, so an index that is not a place
    # is refused (400) on both, where REST used to take it as the bottom.
    test "index takes top, bottom, a number or a numeric string, and refuses anything else", %{
      conn: conn,
      card: card,
      other: other,
      todo: todo
    } do
      third = card_fixture(todo, %{"title" => "Third"})

      move = fn c, index ->
        conn |> post("/api/cards/#{c.id}/move", %{index: index}) |> json_response(200)
        order(todo)
      end

      assert move.(third, "top") == ["Third", "First", "Second"]
      assert move.(third, "bottom") == ["First", "Second", "Third"]
      assert move.(third, 0) == ["Third", "First", "Second"]
      assert move.(third, "1") == ["First", "Third", "Second"]

      for bad <- ["middle", 1.5, true, -1] do
        assert %{"error" => "index must be top, bottom" <> _} =
                 conn |> post("/api/cards/#{card.id}/move", %{index: bad}) |> json_response(400)
      end

      assert move.(other, nil) == ["First", "Third", "Second"]
    end

    test "an unknown list is a 404", %{conn: conn, card: card} do
      assert %{"error" => error} =
               conn
               |> post("/api/cards/#{card.id}/move", %{column: "Nowhere"})
               |> json_response(404)

      assert error =~ "column"
    end
  end

  describe "archive, restore and delete" do
    test "archive hides the card, restore brings it back, delete removes it", %{
      conn: conn,
      card: card
    } do
      assert %{"card" => %{"archived_at" => archived_at}} =
               conn |> post("/api/cards/#{card.id}/archive") |> json_response(200)

      assert archived_at
      assert Boards.Cards.get_card!(card.id).archived_at

      assert %{"card" => %{"archived_at" => nil}} =
               conn |> post("/api/cards/#{card.id}/restore") |> json_response(200)

      assert %{"ok" => true} = conn |> delete("/api/cards/#{card.id}") |> json_response(200)
      assert Boards.Cards.get_card(card.id) == nil
    end

    test "listing leaves archived cards out; archived=true lists them alone, all lists both", %{
      conn: conn,
      board: board,
      card: card,
      other: other
    } do
      {:ok, _} = Boards.Cards.archive_card(card)

      ids = fn query ->
        conn
        |> get("/api/boards/#{board.id}/cards#{query}")
        |> json_response(200)
        |> Map.fetch!("cards")
        |> Enum.map(& &1["id"])
      end

      assert ids.("") == [other.id]
      assert ids.("?archived=true") == [card.id]
      assert Enum.sort(ids.("?archived=all")) == Enum.sort([card.id, other.id])
    end
  end

  describe "votes" do
    test "a count that is missing, not a number, negative or over the cap is a 422", %{
      conn: conn,
      card: card
    } do
      assert %{"error" => "count is required"} =
               conn |> post("/api/cards/#{card.id}/vote", %{}) |> json_response(422)

      assert %{"error" => "count must be a whole number"} =
               conn |> post("/api/cards/#{card.id}/vote", %{count: "two"}) |> json_response(422)

      assert %{"error" => "Votes can't be negative."} =
               conn |> post("/api/cards/#{card.id}/vote", %{count: -1}) |> json_response(422)

      assert %{"error" => error} =
               conn |> post("/api/cards/#{card.id}/vote", %{count: 99}) |> json_response(422)

      assert error =~ "At most"
      assert Boards.Cards.get_card!(card.id) |> Slipdock.Votes.mine(conn_user(conn)) == 0
    end

    test "a count as a string is read as a number", %{conn: conn, card: card} do
      assert %{"my_votes" => 2} =
               conn |> post("/api/cards/#{card.id}/vote", %{count: "2"}) |> json_response(200)
    end

    test "a reader's vote counts but its comment is dropped; a writer's comment is kept", %{
      card: card,
      board: board
    } do
      import Ecto.Query

      reader = user_fixture("votes.reader@example.com")
      writer = user_fixture("votes.writer@example.com")
      share_fixture(board, reader, "read")
      share_fixture(board, writer, "write")

      for user <- [reader, writer] do
        assert %{"my_votes" => 1} =
                 conn_as(user)
                 |> put_req_header("accept", "application/json")
                 |> post("/api/cards/#{card.id}/vote", %{count: 1, comment: "graffiti"})
                 |> json_response(200)
      end

      comments =
        Slipdock.Repo.all(
          from(v in Slipdock.Boards.Vote,
            where: v.card_id == ^card.id,
            select: {v.user_id, v.count, v.comment}
          )
        )

      assert Enum.sort(comments) ==
               Enum.sort([{reader.id, 1, nil}, {writer.id, 1, "graffiti"}])
    end
  end

  defp conn_user(_conn), do: user_fixture()

  describe "links between cards" do
    test "added, refused to itself or with an unknown kind, and removed by id", %{
      conn: conn,
      card: card,
      other: other
    } do
      assert %{"card" => %{"links" => [%{"id" => link_id}]}} =
               conn
               |> post("/api/cards/#{card.id}/links", %{to: other.id, kind: "relates"})
               |> json_response(201)

      assert %{"error" => "A card can't link to itself."} =
               conn
               |> post("/api/cards/#{card.id}/links", %{to: card.id, kind: "relates"})
               |> json_response(422)

      assert %{"error" => "Unknown link kind."} =
               conn
               |> post("/api/cards/#{card.id}/links", %{to: other.id, kind: "loves"})
               |> json_response(422)

      assert %{"error" => "link not found"} =
               conn |> delete("/api/cards/#{card.id}/links/999999999") |> json_response(404)

      # Either end may remove it: the link is found among the incoming ones too.
      assert %{"card" => %{"links" => []}} =
               conn |> delete("/api/cards/#{other.id}/links/#{link_id}") |> json_response(200)
    end

    test "linking to a card the caller cannot read is refused", %{conn: conn, card: card} do
      stranger = user_fixture("cards.stranger@example.com")
      theirs = board_fixture(%{"name" => "Theirs"}, owner: stranger)
      hidden = card_fixture(hd(theirs.columns), %{"title" => "Hidden"})

      assert conn
             |> post("/api/cards/#{card.id}/links", %{to: hidden.id, kind: "relates"})
             |> json_response(403)

      assert Boards.Cards.get_card!(card.id).links_out == []
    end
  end

  describe "the smaller contents" do
    test "a comment, a checklist item and a status update land on the card", %{
      conn: conn,
      card: card
    } do
      assert %{"comment" => %{"body" => "Looks fine"}} =
               conn
               |> post("/api/cards/#{card.id}/comments", %{body: "Looks fine"})
               |> json_response(201)

      assert %{"item" => %{"text" => "Write it", "done" => false}} =
               conn
               |> post("/api/cards/#{card.id}/checklist", %{text: "Write it"})
               |> json_response(201)

      assert %{"card" => %{"status_updates" => [%{"health" => "at_risk"}]}} =
               conn
               |> post("/api/cards/#{card.id}/status", %{health: "at_risk", body: "slipping"})
               |> json_response(201)

      card = Boards.Cards.get_card!(card.id)
      assert [%{body: "Looks fine"}] = card.comments
      assert [%{text: "Write it"}] = card.checklist_items
    end

    test "a comment with ★★★ in backticks in a list is saved whole, never a 500 (#3619)", %{
      conn: conn,
      card: card
    } do
      # `★` is E2 98 85, and 0x85 is the byte a regex without `u` reads as a line break.
      body = "**Rated.** (`★★★`)\n\n- first (`★★★`)\n- **Build failed** à côté ★"

      assert %{"comment" => %{"body" => ^body}} =
               conn
               |> post("/api/cards/#{card.id}/comments", %{body: body})
               |> json_response(201)

      assert [%{body: ^body}] = Boards.Cards.get_card!(card.id).comments
    end

    test "a comment carries its author; one without is null", %{
      conn: conn,
      user: user,
      card: card
    } do
      author = %{
        "id" => user.id,
        "email" => user.email,
        "name" => Slipdock.Accounts.User.display_name(user)
      }

      assert %{"comment" => %{"author" => ^author}} =
               conn
               |> post("/api/cards/#{card.id}/comments", %{body: "Signed"})
               |> json_response(201)

      {:ok, _} = Boards.Comments.add_comment(card, "From an automation")

      %{"card" => %{"comments" => comments}} =
        conn |> get("/api/cards/#{card.id}") |> json_response(200)

      authors = Map.new(comments, &{&1["body"], &1["author"]})
      assert authors == %{"From an automation" => nil, "Signed" => author}
    end

    test "adding, ticking and removing a checklist item over the API is in the activity log",
         %{conn: conn, card: card} do
      %{"item" => %{"id" => id}} =
        conn |> post("/api/cards/#{card.id}/checklist", %{text: "Write it"}) |> json_response(201)

      conn |> post("/api/checklist/#{id}/toggle") |> json_response(200)
      conn |> delete("/api/checklist/#{id}") |> json_response(200)

      %{"activity" => activity} =
        conn |> get("/api/boards/#{card.board_id}/activity?card=#{card.id}") |> json_response(200)

      assert [
               "removed a checklist item from " <> _,
               "ticked a checklist item on " <> _,
               "added a checklist item to " <> _
             ] =
               activity |> Enum.filter(&(&1["kind"] == "checklist")) |> Enum.map(& &1["message"])
    end

    test "a status update with an unknown health is a validation failure", %{
      conn: conn,
      card: card
    } do
      assert %{"error" => "validation failed"} =
               conn
               |> post("/api/cards/#{card.id}/status", %{health: "fine-ish"})
               |> json_response(422)
    end

    test "a card comment is deleted by the shared route; an unknown one is a 404", %{
      conn: conn,
      card: card
    } do
      {:ok, comment} = Boards.Comments.add_comment(card, "Typo")

      assert %{"ok" => true} = conn |> delete("/api/comments/#{comment.id}") |> json_response(200)
      assert Boards.Cards.get_card!(card.id).comments == []

      for id <- ["999999999", "abc"] do
        assert %{"error" => "item not found"} =
                 conn |> delete("/api/comments/#{id}") |> json_response(404)
      end
    end

    test "someone who can only read cannot remove a link from the card", %{
      card: card,
      board: board
    } do
      {:ok, url} = Boards.CardUrls.add_card_url(card, %{"url" => "https://example.com"})
      reader = user_fixture("cards.reader@example.com")
      share_fixture(board, reader, "read")

      assert conn_as(reader)
             |> put_req_header("accept", "application/json")
             |> delete("/api/cards/#{card.id}/urls/#{url.id}")
             |> json_response(403)

      assert Slipdock.Repo.get(Slipdock.Boards.CardUrl, url.id)
    end
  end

  describe "sub-boards" do
    test "an unknown template is a 404 and no sub-board is made", %{conn: conn, card: card} do
      assert %{"error" => "template not found"} =
               conn
               |> post("/api/cards/#{card.id}/subboard", %{template: "No Such Template"})
               |> json_response(404)

      assert Boards.Cards.get_card!(card.id).sub_board == nil
    end
  end

  describe "archived, as the guide documents it (#1020)" do
    setup do
      [_, section] = String.split(SlipdockWeb.APIGuide.markdown(), "\n## Every endpoint\n")
      [section | _] = String.split(section, "\n## ", parts: 2)
      %{section: section}
    end

    test "the endpoints section names archived as a create field and how to archive later", %{
      section: section
    } do
      assert section =~ "Create also takes `archived`"
      assert section =~ "update does not"
      assert section =~ "POST /api/cards/:id/archive"
      assert section =~ "POST /api/cards/:id/restore"
    end

    test "update leaves archived alone, as the guide says", %{conn: conn, card: card} do
      conn
      |> patch("/api/cards/#{card.id}", %{archived: true, title: "Renamed"})
      |> json_response(200)

      reloaded = Boards.Cards.get_card!(card.id)
      assert reloaded.title == "Renamed"
      refute reloaded.archived_at
    end

    test "the archive and restore endpoints the guide names put a card away and back", %{
      conn: conn,
      card: card
    } do
      conn |> post("/api/cards/#{card.id}/archive") |> json_response(200)
      assert Boards.Cards.get_card!(card.id).archived_at

      conn |> post("/api/cards/#{card.id}/restore") |> json_response(200)
      refute Boards.Cards.get_card!(card.id).archived_at
    end
  end

  describe "a card whose text has a path followed by a non-ASCII character (#2019)" do
    # #2018's description said "priv/repo/migrations/…": the handbook's path
    # scan kept half of the "…", and the card's JSON could not be encoded (500).
    setup %{user: user, board: board, todo: todo} do
      {:ok, _} = Slipdock.Handbook.install(user, board)
      data = Enum.find(Slipdock.Handbook.find(board).pages, &(&1.title == "Data model"))

      {:ok, _} =
        Slipdock.Wiki.update_page(data, %{
          "front_matter" => "---\nhandbook: data-model\ncovers: [priv/repo/**]\n---\n"
        })

      card =
        card_fixture(todo, %{
          "title" => "Add a column",
          "description" => "Adds a migration under priv/repo/migrations/… → café.ex"
        })

      %{card: card}
    end

    test "GET /api/cards/:id is 200 and names the page that covers it", %{user: user, card: card} do
      body = user |> with_token([]) |> get("/api/cards/#{card.id}") |> json_response(200)

      assert body["card"]["id"] == card.id
      whys = Enum.map(body["card"]["handbook"]["suggested"], & &1["why"])
      assert "covers priv/repo/migrations/" in whys
    end

    test "MCP get_card renders it too", %{user: user, card: card} do
      result =
        user
        |> with_token([])
        |> put_req_header("content-type", "application/json")
        |> post(
          "/mcp",
          Jason.encode!(%{
            jsonrpc: "2.0",
            id: 1,
            method: "tools/call",
            params: %{name: "get_card", arguments: %{"card" => card.id}}
          })
        )
        |> json_response(200)

      got = mcp_data(result["result"])
      assert got["id"] == card.id
      assert "covers priv/repo/migrations/" in Enum.map(got["handbook"]["suggested"], & &1["why"])
    end
  end
end

defmodule SlipdockWeb.API.CardControllerLimitTest do
  @moduledoc """
  The 402s a card endpoint answers when the owner's account is full.
  """
  use SlipdockWeb.ConnCase, async: true

  import Slipdock.Fixtures

  alias Slipdock.{Boards, Settings}

  setup %{conn: conn, user: user} do
    board = board_fixture(%{"name" => "Full"}, owner: user)
    card = card_fixture(hd(board.columns), %{"title" => "Archived one"})
    {:ok, _} = Boards.Cards.archive_card(card)

    {:ok, _} =
      Settings.complete_setup(%{"admin_email" => "admin@example.com", "free_card_limit" => 1})

    card_fixture(hd(board.columns), %{"title" => "The only one"})

    %{conn: put_req_header(conn, "accept", "application/json"), card: card}
  end

  test "restoring an archived card past the limit is a 402 and it stays archived", %{
    conn: conn,
    card: card
  } do
    body = conn |> post("/api/cards/#{card.id}/restore") |> json_response(402)

    assert body["error"] == "card_limit_reached"
    assert body["retryable"] == false
    assert Boards.Cards.get_card!(card.id).archived_at
  end
end

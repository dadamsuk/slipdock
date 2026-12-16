defmodule SlipdockWeb.QualityAPITest do
  @moduledoc """
  A board's quality numbers over REST (#1796): `GET
  /api/boards/:board/quality?days=` answers `Slipdock.Quality`'s report to
  anyone who can read the board, and refuses a board the caller can't.
  """
  use SlipdockWeb.ConnCase, async: true

  import Ecto.Query
  import Slipdock.Fixtures

  alias Slipdock.Repo
  alias Slipdock.Boards.Card

  setup %{conn: conn, user: user} do
    board = board_fixture(%{"name" => "Checked"}, owner: user)
    [_backlog, todo | _] = board.columns

    # Accepted 36 hours ago: inside the default 30 days, and in the middle of
    # `?days=1`'s window before, not on its edge. The request reads the clock
    # again, so a card exactly 2 days old would drop out of that window
    # whenever a second ticked over in between (#1928).
    for rejections <- [0, 0, 3] do
      card = card_fixture(todo)

      Repo.update_all(from(c in Card, where: c.id == ^card.id),
        set: [
          verify_state: "accepted",
          verify_at: DateTime.add(DateTime.utc_now(:second), -36 * 3600),
          verify_rejections: rejections
        ]
      )
    end

    %{conn: put_req_header(conn, "accept", "application/json"), board: board}
  end

  defp rest(conn, board, query \\ ""),
    do: conn |> get("/api/boards/#{board.code}/quality#{query}") |> json_response(200)

  test "answers the report, by code or id", %{conn: conn, board: board} do
    body = rest(conn, board)
    assert body["board"] == %{"id" => board.id, "code" => board.code}
    q = body["quality"]
    assert q["days"] == 30

    assert %{"accepted" => 3, "first_time_right" => 2, "rejections" => 3, "per_card" => 1.0} =
             q["verified"]

    assert [%{"title" => "unmapped", "cards" => 3}] = q["areas"]
    assert %{"jobs" => 0, "per_100" => %{"timeouts" => nil}} = q["jobs"]
    assert %{"incidents" => 0} = q["health"]
    assert %{"accepted" => 0} = q["previous"]

    assert %{"rejections" => 0, "unparted" => 0, "by_part" => [], "by_rule" => []} =
             q["rejections"]

    assert q["audits"] == %{"audits" => 0, "agreed" => 0, "disagreed" => 0}

    zero = %{"A" => 0, "B" => 0, "C" => 0, "D" => 0, "none" => 0, "verdicts" => 0}
    assert q["cold_read"] == Map.put(zero, "previous", zero)

    assert conn |> get("/api/boards/#{board.id}/quality") |> json_response(200)
  end

  test "rejections come in parts and by rule (#1798)", %{conn: conn, board: board} do
    [_backlog, todo | _] = board.columns
    card = card_fixture(todo)
    now = DateTime.utc_now(:second)

    Repo.insert!(%Slipdock.Boards.Comment{
      card_id: card.id,
      body: "**Rejected** by c.\n\nNo\n\nChecks:\n\n- the ask: misses\n- ARCH-1 must: broken",
      inserted_at: now,
      updated_at: now
    })

    r = rest(conn, board)["quality"]["rejections"]
    assert r["rejections"] == 1

    assert r["by_part"] == [
             %{"part" => "ask", "count" => 1},
             %{"part" => "rules", "count" => 1}
           ]

    assert [%{"id" => "ARCH-1", "count" => 1, "page" => nil}] = r["by_rule"]
  end

  test "?days= narrows the window", %{conn: conn, board: board} do
    q = rest(conn, board, "?days=1")["quality"]
    assert q["days"] == 1
    assert q["verified"]["accepted"] == 0
    assert q["previous"]["accepted"] == 3
  end

  test "someone the board is shared with for reading may look", %{board: board} do
    reader = user_fixture("quality-reader@example.com")
    share_fixture(board, [reader], "read")

    {token, _} = Slipdock.Accounts.create_api_token(reader, "agent")

    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token)
      |> put_req_header("accept", "application/json")

    assert rest(conn, board)["quality"]["verified"]["accepted"] == 3
  end

  test "a board the caller can't read is refused", %{conn: conn} do
    theirs = board_fixture(%{"name" => "Theirs"}, owner: user_fixture("q-other@example.com"))
    assert conn |> get("/api/boards/#{theirs.code}/quality") |> json_response(404)
  end
end

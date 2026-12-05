defmodule SlipdockWeb.API.AuthorizeUnconfinedTest do
  @moduledoc """
  Every refusal of a token confined to some boards comes from
  `Authorize.unconfined/2` (#3362), in the words each route used before.
  Each route refuses a confined token and lets an unconfined one past the
  check. `test/slipdock/confined_token_refusals_test.exs` fails on a copy
  written anywhere else.
  """
  use SlipdockWeb.ConnCase, async: true

  import Slipdock.Fixtures

  alias Slipdock.Accounts
  alias SlipdockWeb.API.Authorize

  @install_tool "this token is confined to some boards, so it can't make one"

  @enrol_machine "this API token is limited to some boards, so it can't enrol a machine: " <>
                   "machines belong to the account (use a token without a board limit)"

  @manage_machines "this API token is limited to some boards, so it can't manage machines: " <>
                     "they belong to the account (use a token without a board limit)"

  @ask "this API token's scope doesn't allow it: ask reads across every board, " <>
         "and this token is confined to some (use search, or an unscoped token)"

  setup %{user: user} do
    board = board_fixture(%{"name" => "Confined", "code" => "conf3362"}, owner: user)
    {confined, _} = Accounts.create_api_token(user, "confined", scope_boards: [board.id])
    {whole, _} = Accounts.create_api_token(user, "whole")
    %{board: board, confined: bearer(confined), whole: bearer(whole)}
  end

  defp bearer(token),
    do:
      build_conn()
      |> put_req_header("accept", "application/json")
      |> put_req_header("authorization", "Bearer " <> token)

  defp assigns(token), do: %{assigns: %{api_token: token}}

  describe "unconfined/2" do
    test "a session, a whole-account token and an empty scope pass" do
      for token <- [nil, %{scope_boards: []}, %{scope_boards: nil}] do
        assert Authorize.unconfined(assigns(token), :ask) == :ok
        assert Authorize.unconfined(assigns(token), "create boards") == :ok
      end
    end

    test "a confined token is refused with the named refusal's words" do
      token = %{scope_boards: [1]}

      for {name, words} <- [
            install_tool: @install_tool,
            enrol_machine: @enrol_machine,
            manage_machines: @manage_machines,
            ask: @ask
          ] do
        assert Authorize.unconfined(assigns(token), name) == {:error, :forbidden, words}
      end
    end

    test "a verb phrase gives the general refusal (#3361)" do
      assert {:error, :forbidden,
              "this API token's scope doesn't allow it to create boards: " <> _} =
               Authorize.unconfined(assigns(%{scope_boards: [1]}), "create boards")
    end
  end

  test "installing a tool", ctx do
    assert %{"error" => "forbidden: " <> @install_tool} =
             ctx.confined |> post("/api/tools/no-such-tool/install", %{}) |> json_response(403)

    # Past the scope check, the next refusal is about the tool, not the token.
    assert %{"error" => error} =
             ctx.whole |> post("/api/tools/no-such-tool/install", %{}) |> json_response(404)

    refute error =~ "confined"
  end

  test "enrolling a machine through the runner wizard", ctx do
    path = "/api/boards/#{ctx.board.id}/runners/setup"

    assert %{"error" => "forbidden: " <> @enrol_machine} =
             ctx.confined |> post(path, %{"scenario" => "daemon"}) |> json_response(403)

    assert Slipdock.Machines.list_enrolment_keys(ctx.user) == []

    assert %{"enrolment_key" => "sde_" <> _} =
             ctx.whole |> post(path, %{"scenario" => "daemon"}) |> json_response(201)
  end

  test "the machine routes", ctx do
    assert %{"error" => @manage_machines} =
             ctx.confined |> get("/api/machines") |> json_response(403)

    assert ctx.whole |> get("/api/machines") |> json_response(200)
  end

  test "asking the assistant, over REST and MCP", ctx do
    Slipdock.AIStub.reply_with("should not be asked")

    assert %{"error" => "forbidden: " <> @ask} =
             ctx.confined |> get("/api/ask", %{"q" => "anything"}) |> json_response(403)

    assert {true, @ask} = call_mcp_tool(ctx.confined, "ask", %{question: "anything"})
    refute_receive {:ai_request, _}
  end
end

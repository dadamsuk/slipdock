defmodule SlipdockWeb.API.ConversationController do
  @moduledoc "Captured conversations (#4376): made from `SlipdockWeb.Ops.CaptureConversation`."
  use SlipdockWeb, :controller

  action_fallback SlipdockWeb.API.FallbackController

  def create(conn, params),
    do: SlipdockWeb.Ops.REST.run(conn, SlipdockWeb.Ops.CaptureConversation, params)
end

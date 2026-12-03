defmodule SlipdockWeb.Ops.CaptureConversation do
  @moduledoc """
  A conversation captured into the person's Knowledge Base (#4376), defined
  once: REST's `POST /api/conversations`, the MCP tool and `slipdock
  capture`. `Slipdock.Wiki.Conversations` trims the transcript and keeps one
  page per session.

  A new or changed page queues its extraction, one job in the Knowledge
  Base's `memory` runner pool carrying the page's code (#4379): the
  answer's `job`.

  It asks only for write on the Knowledge Base, so a token limited to that
  one board (what a hook on a machine is given) can capture, and nothing
  else of the account is within its reach.
  """
  @behaviour SlipdockWeb.Ops.Op

  import SlipdockWeb.Ops.Shared, only: [via: 1]

  alias Slipdock.Wiki.{Conversations, KnowledgeBase}
  alias SlipdockWeb.API.Authorize

  @impl true
  def definition do
    %{
      name: "capture_conversation",
      title: "Capture a conversation",
      summary:
        "Saves a transcript (Claude Code JSONL or chat text) as one page per session_id in " <>
          "the Knowledge Base's Conversations/YYYY-MM/, trimmed. The same session_id again: " <>
          "a new revision. A new or changed page queues one memory pool job (prompt: its code).",
      verb: :post,
      path: "/api/conversations",
      permission: {:wiki, :write},
      writes?: true,
      status: &status/1,
      params: [
        %{
          name: "transcript",
          type: :string,
          required: true,
          doc: "The raw transcript: a Claude Code session file (JSONL) or a chat as plain text."
        },
        %{
          name: "source",
          type: {:enum, Conversations.sources()},
          required: true,
          doc: "code for a coding session, chat for a chat."
        },
        %{
          name: "session_id",
          type: :string,
          required: true,
          doc: "The session's own id: the same id again updates its page."
        },
        %{name: "project", type: :string, doc: "The project it was in, for the title."},
        %{
          name: "started",
          type: :string,
          doc: "When it started, ISO 8601 (a session file's first time when left out)."
        },
        %{
          name: "ended",
          type: :string,
          doc: "When it ended, ISO 8601 (a session file's last time when left out)."
        }
      ],
      cli: %{
        command: "capture",
        positional: [],
        flags: %{
          "file" => %{param: "transcript", read: :file},
          "source" => %{param: "source"},
          "session" => %{param: "session_id"},
          "project" => %{param: "project"},
          "started" => %{param: "started"},
          "ended" => %{param: "ended"}
        }
      }
    }
  end

  defp status(%{capture: %{status: :created}}), do: :created
  defp status(_result), do: :ok

  @impl true
  def run(params, auth) do
    user = auth.assigns.current_user

    with {:ok, kb} <- KnowledgeBase.ensure(user),
         :ok <- Authorize.board(auth, kb, :write),
         {:ok, capture} <-
           Conversations.capture(user, kb, params, via: via(auth), agent: agent(auth)) do
      {:ok, %{capture: json(capture)}}
    end
  end

  defp agent(auth) do
    case auth.assigns[:api_token] do
      %{label: label} -> label
      _ -> nil
    end
  end

  @doc "A capture as every surface gives it."
  def json(%{page: page, status: status, cut: cut} = capture) do
    %{
      code: page.code,
      title: page.title,
      status: status,
      chars: String.length(page.body),
      cut: cut,
      # Its extraction job in the `memory` pool (#4379): queued now, or
      # still queued from before; nil when unchanged.
      job: job_id(capture[:job])
    }
  end

  defp job_id(%{id: id}), do: id
  defp job_id(_), do: nil
end

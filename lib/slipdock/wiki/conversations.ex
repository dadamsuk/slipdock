defmodule Slipdock.Wiki.Conversations do
  @moduledoc """
  Conversations captured into the person's Knowledge Base (#4376, the
  `capture_conversation` operation): one page per session, so what was
  decided in it can be read, and drawn out, after the session is gone.

  A transcript comes in raw, a Claude Code session file or a chat as plain
  text, and is trimmed (`Slipdock.Wiki.Conversations.Transcript`). The page
  is filed in `Conversations/YYYY-MM/`, titled `YYYY-MM-DD HH.MM <source>
  <project or chat> <short id>` in the person's own timezone, and its front
  matter says what it is: `source`, `session_id`, `project`, `started`,
  `ended` and `extraction: pending`, which whatever reads it next turns to
  done.

  A session is captured more than once (Claude Code's hook fires before a
  compaction and again at the end): the page with that `session_id` gets the
  new text as a new revision and `extraction: pending` again, so a session
  is always one page. Its title and folder stay as they were.

  The answer's `status` is `created`, `updated`, or `unchanged` for the
  same text again. A created or updated page queues its extraction, one
  job in the Knowledge Base's `memory` runner pool carrying the page's code
  (`Slipdock.Wiki.Conversations.Extraction`, #4379): the answer's `job`.
  """

  import Ecto.Query, warn: false

  alias Slipdock.Accounts.User
  alias Slipdock.Boards.Board
  alias Slipdock.{Repo, Timezones, Wiki}
  alias Slipdock.Wiki.{Folders, FrontMatter, Page, QuickNote}
  alias Slipdock.Wiki.Conversations.{Extraction, Transcript}

  @folder "Conversations"
  @sources ~w(code chat)

  # A session id is somebody else's (Claude Code's, an app's): a UUID in
  # practice. Held to plain characters, as it goes into front matter and
  # the title.
  @session_id ~r/\A[A-Za-z0-9][A-Za-z0-9._:-]{0,127}\z/

  @doc "The `source`s a capture takes."
  def sources, do: @sources

  @doc "The top folder captures go in."
  def folder, do: @folder

  @doc """
  Captures a transcript onto `board` (the person's Knowledge Base) for
  `user`. `attrs` (string keys): `transcript`, `source` (`code` or `chat`),
  `session_id`, and optionally `project`, `started` and `ended` (ISO 8601;
  a Claude Code file's own first and last times when left out).

  `{:ok, %{page:, status:, cut:, job:}}`, `status` being `:created`,
  `:updated` or `:unchanged`, `cut` the characters the cap took out and
  `job` the extraction job queued for it, or still queued from before (nil
  when unchanged, or when the queue held it back); or
  `{:error, :unprocessable_entity, message}` for what can't be captured, or
  an error `Slipdock.Wiki.create_page/3` would give.

  Options: `:via` and `:agent`, recorded on the revision, and `:at`, the
  time to name a capture with no times of its own after (now by default).
  """
  def capture(%User{} = user, %Board{} = board, attrs, opts \\ []) do
    with {:ok, source} <- source(attrs["source"]),
         {:ok, session} <- session_id(attrs["session_id"]),
         {:ok, started} <- time(attrs, "started"),
         {:ok, ended} <- time(attrs, "ended"),
         # Write on the Knowledge Base, where the page goes, or is already
         # (`Slipdock.Policy`, `:create_wiki_item`): asked before anything
         # is trimmed or looked up.
         :ok <- Slipdock.Policy.authorize(:create_wiki_item, board),
         trimmed = Transcript.trim(attrs["transcript"] || ""),
         :ok <- kept(trimmed) do
      meta = %{
        source: source,
        session_id: session,
        project: QuickNote.clean_title(attrs["project"]),
        started: started || trimmed.started,
        ended: ended || trimmed.ended
      }

      # One page per session even when two captures of it arrive at once
      # (the hook's PreCompact and SessionEnd can): the look-up and the write
      # are one at a time for a session.
      :global.trans({{__MODULE__, board.id, session}, self()}, fn ->
        upsert(user, board, meta, trimmed, opts)
      end)
    end
  end

  defp source(source) when source in @sources, do: {:ok, source}
  defp source(_), do: refuse("source must be code or chat")

  defp session_id(id) when is_binary(id) do
    if Regex.match?(@session_id, id),
      do: {:ok, id},
      else:
        refuse(
          "session_id must be letters, digits and . _ : - (128 at most), as a session's id is"
        )
  end

  defp session_id(_), do: refuse("session_id is required")

  defp time(attrs, key) do
    case attrs[key] do
      nil ->
        {:ok, nil}

      "" ->
        {:ok, nil}

      text ->
        case DateTime.from_iso8601(to_string(text)) do
          {:ok, at, _offset} -> {:ok, DateTime.truncate(at, :second)}
          _ -> refuse("#{key} must be a time in ISO 8601, like 2026-12-03T14:10:00Z")
        end
    end
  end

  defp kept(%{text: ""}), do: refuse("the transcript has nothing left to keep once trimmed")
  defp kept(_trimmed), do: :ok

  defp refuse(message), do: {:error, :unprocessable_entity, message}

  defp upsert(user, board, meta, trimmed, opts) do
    written =
      case find(board, meta.session_id) do
        nil -> create(user, board, meta, trimmed, opts)
        page -> update(user, page, meta, trimmed, opts)
      end

    with {:ok, capture} <- written do
      {:ok, Map.put(capture, :job, extraction(board, capture))}
    end
  end

  # A new or changed page queues its extraction (#4379); the same text
  # again has nothing new to draw out.
  defp extraction(_board, %{status: :unchanged}), do: nil
  defp extraction(board, %{page: page}), do: Extraction.queue(board, page)

  @doc "The capture page of `session_id` on `board`, or nil."
  def find(%Board{id: board_id}, session_id) do
    pattern = "%session_id:%" <> session_id <> "%"

    from(p in Page, where: p.board_id == ^board_id and like(p.front_matter, ^pattern))
    |> Repo.all()
    # The pattern finds candidates; the key itself says which is it (a `_`
    # in a LIKE pattern matches any character, and the id could be another
    # key's value).
    |> Enum.find(
      &(FrontMatter.get(FrontMatter.yaml(&1.front_matter), "session_id") == session_id)
    )
  end

  defp create(user, board, meta, trimmed, opts) do
    local =
      Timezones.to_local(meta.started || meta.ended || opts[:at] || now(), Timezones.of(user))

    with {:ok, folder} <-
           Folders.ensure_path(board, nil, [@folder, Calendar.strftime(local, "%Y-%m")]),
         {:ok, page} <-
           Wiki.create_page(
             board,
             %{
               "title" => title(local, meta),
               "body" => trimmed.text,
               "folder_id" => folder.id,
               "front_matter" => header(nil, meta)
             },
             write_opts(user, opts, "Conversation captured")
           ) do
      {:ok, %{page: page, status: :created, cut: trimmed.cut}}
    end
  end

  defp update(user, page, meta, trimmed, opts) do
    header = header(page.front_matter, meta)

    if page.body == trimmed.text and page.front_matter == header do
      {:ok, %{page: page, status: :unchanged, cut: trimmed.cut}}
    else
      # Its own revision, never folded into the last one: a capture's
      # history is each time it was sent.
      opts = [new_revision: true] ++ write_opts(user, opts, "Conversation captured again")

      with {:ok, page} <-
             Wiki.update_page(page, %{"body" => trimmed.text, "front_matter" => header}, opts) do
        {:ok, %{page: page, status: :updated, cut: trimmed.cut}}
      end
    end
  end

  defp now, do: DateTime.utc_now(:second)

  defp write_opts(user, opts, message),
    do: [user: user, via: opts[:via] || "web", agent: opts[:agent], message: message]

  defp title(local, meta) do
    short = meta.session_id |> String.replace(~r/[^A-Za-z0-9]/, "") |> String.slice(0, 8)

    Enum.join(
      [Calendar.strftime(local, "%Y-%m-%d %H.%M"), meta.source, meta.project || "chat", short],
      " "
    )
  end

  # The page's front matter with the capture's keys set (and any other key
  # somebody added left as it is); a time the capture doesn't know leaves
  # the one the page has.
  defp header(existing, meta) do
    yaml =
      [
        {"source", meta.source},
        {"session_id", meta.session_id},
        {"project", meta.project},
        {"started", iso(meta.started)},
        {"ended", iso(meta.ended)},
        {"extraction", "pending"}
      ]
      |> Enum.reduce(FrontMatter.yaml(existing) || "", fn
        {_key, nil}, yaml -> yaml
        {key, value}, yaml -> FrontMatter.put(yaml, key, value)
      end)

    FrontMatter.with_yaml(existing, yaml)
  end

  defp iso(nil), do: nil

  defp iso(%DateTime{} = at),
    do:
      at |> DateTime.shift_zone!("Etc/UTC") |> DateTime.truncate(:second) |> DateTime.to_iso8601()
end

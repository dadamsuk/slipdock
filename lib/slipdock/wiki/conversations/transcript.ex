defmodule Slipdock.Wiki.Conversations.Transcript do
  @moduledoc """
  A conversation's transcript trimmed to what is worth reading again
  (#4376): what the person said, what the assistant answered, and each tool
  call's name with its short arguments. Tool results, file contents and the
  assistant's thinking are dropped: they are most of a coding session's
  bytes and none of its decisions.

  Two shapes come in. A Claude Code session file is JSONL, one event per
  line: `user` and `assistant` events carry a `message` whose `content` is a
  string or a list of blocks (`text`, `thinking`, `tool_use`,
  `tool_result`, `image`). Anything else is plain text, as a chat is
  copied out of an app, and is kept as written, its blank lines tidied.

  What is left is capped at 60,000 characters: over that, the first and
  last 30,000 stay and a line between them says how much was cut. The
  start of a session says what it set out to do and the end what came of
  it; the middle is the working.
  """

  @cap 60_000
  @keep 30_000

  # A string argument is cut to this, and a call's arguments to this in all.
  @arg_chars 100
  @args_chars 240

  # Arguments that carry a file's contents rather than say which file: shown
  # by their size alone.
  @contents ~w(content new_string old_string edits new_source)

  @doc "The cap, in characters."
  def cap, do: @cap

  @doc """
  Trims `raw`. `%{text:, format:, started:, ended:, cut:}`: `format` is
  `:jsonl` or `:text`; `started` and `ended` are the first and last event
  times a JSONL file carries (nil for plain text); `cut` is how many
  characters the cap took out of the middle (0 when none).
  """
  def trim(raw) when is_binary(raw) do
    raw = scrub(raw)

    {format, text, times} =
      case events(raw) do
        [] -> {:text, plain(raw), []}
        events -> {:jsonl, render(events), times(events)}
      end

    {text, cut} = cap_text(text)

    %{
      text: text,
      format: format,
      started: List.first(times),
      ended: List.last(times),
      cut: cut
    }
  end

  # Not UTF-8 (a chat saved in another encoding) is read as Latin-1 rather
  # than refused: a capture is worth more than its accents.
  defp scrub(raw) do
    if String.valid?(raw),
      do: raw,
      else: :unicode.characters_to_binary(raw, :latin1, :utf8)
  end

  ## JSONL ----------------------------------------------------------------------

  # The conversation's events, or [] when this isn't a Claude Code session
  # file. A line that isn't JSON (one cut off as the file was being written)
  # is passed over.
  defp events(raw) do
    events =
      for line <- String.split(raw, "\n"),
          line = String.trim(line),
          String.starts_with?(line, "{"),
          {:ok, %{} = event} <- [Jason.decode(line)],
          do: event

    if Enum.any?(events, &conversation?/1), do: events, else: []
  end

  defp conversation?(%{"type" => type, "message" => %{}}) when type in ["user", "assistant"],
    do: true

  defp conversation?(_event), do: false

  defp times(events) do
    events
    |> Enum.flat_map(fn event ->
      case DateTime.from_iso8601(to_string(event["timestamp"])) do
        {:ok, at, _} -> [at]
        _ -> []
      end
    end)
    |> Enum.sort(DateTime)
  end

  # Each turn under who said it; one speaker's events in a row (Claude Code
  # writes each block of a reply as an event of its own) are one turn.
  defp render(events) do
    events
    |> Enum.flat_map(&parts/1)
    |> Enum.chunk_by(&elem(&1, 0))
    |> Enum.map_join("\n\n", fn [{who, _} | _] = parts ->
      "**#{label(who)}:** " <> Enum.map_join(parts, "\n\n", &elem(&1, 1))
    end)
  end

  defp label(:user), do: "User"
  defp label(:assistant), do: "Assistant"

  # A subagent's conversation (`isSidechain`) is the assistant talking to
  # itself, and a meta event (`isMeta`) is the harness's: neither is the
  # person's.
  defp parts(%{"isSidechain" => true}), do: []
  defp parts(%{"isMeta" => true}), do: []

  defp parts(%{"type" => "user", "message" => %{"content" => content}}),
    do: for(text <- user_texts(content), do: {:user, text})

  defp parts(%{"type" => "assistant", "message" => %{"content" => content}}),
    do: for(part <- assistant_parts(content), do: {:assistant, part})

  defp parts(_event), do: []

  defp user_texts(content) when is_binary(content), do: List.wrap(said(content))

  # A tool's result comes back as a user event: it is dropped with the rest
  # of the tool's output.
  defp user_texts(blocks) when is_list(blocks) do
    Enum.flat_map(blocks, fn
      %{"type" => "text", "text" => text} -> List.wrap(said(text))
      %{"type" => "image"} -> ["[image]"]
      _ -> []
    end)
  end

  defp user_texts(_content), do: []

  defp assistant_parts(content) when is_binary(content), do: List.wrap(said(content))

  defp assistant_parts(blocks) when is_list(blocks) do
    Enum.flat_map(blocks, fn
      %{"type" => "text", "text" => text} -> List.wrap(said(text))
      %{"type" => "tool_use", "name" => name} = block -> [tool_call(name, block["input"])]
      # `thinking`, `redacted_thinking`, and anything newer.
      _ -> []
    end)
  end

  defp assistant_parts(_content), do: []

  # What somebody said, with what the harness wraps around it taken off: a
  # local command's output is a tool's, and a system reminder isn't
  # anybody's words. Nil when nothing is left.
  defp said(text) when is_binary(text) do
    text
    |> String.replace(~r/<system-reminder>.*?<\/system-reminder>/su, "")
    |> String.replace(~r/<local-command-(stdout|stderr)>.*?<\/local-command-\1>/su, "")
    |> String.trim()
    |> case do
      "" -> nil
      said -> said
    end
  end

  defp said(_text), do: nil

  @doc """
  A tool call as the trimmed transcript shows it: its name and short
  arguments, `→ Bash(command: mix test)`. A file's contents are shown by
  their size, a long value is cut, and a nested value is left out.
  """
  def tool_call(name, input) do
    args =
      case input do
        %{} = input -> input |> Enum.sort() |> Enum.flat_map(&arg/1)
        _ -> []
      end

    "→ #{name}(" <> shorten(Enum.join(args, ", "), @args_chars) <> ")"
  end

  defp arg({key, value}) when key in @contents and is_binary(value),
    do: ["#{key}: (#{delimit(String.length(value))} chars)"]

  defp arg({key, value}) when key in @contents and is_list(value),
    do: ["#{key}: (#{length(value)})"]

  defp arg({key, value}) when is_binary(value),
    do: ["#{key}: " <> shorten(one_line(value), @arg_chars)]

  defp arg({key, value}) when is_number(value) or is_boolean(value),
    do: ["#{key}: #{value}"]

  defp arg(_nested), do: []

  defp one_line(text), do: text |> String.split() |> Enum.join(" ")

  defp shorten(text, max) do
    if String.length(text) > max, do: String.slice(text, 0, max - 1) <> "…", else: text
  end

  ## Plain text -----------------------------------------------------------------

  defp plain(raw) do
    raw
    |> String.replace("\r\n", "\n")
    |> String.split("\n")
    |> Enum.map_join("\n", &String.trim_trailing/1)
    |> String.replace(~r/\n{3,}/, "\n\n")
    |> String.trim()
  end

  ## The cap ----------------------------------------------------------------------

  defp cap_text(text) do
    length = String.length(text)

    if length <= @cap do
      {text, 0}
    else
      cut = length - 2 * @keep

      marker =
        "\n\n[… #{delimit(cut)} characters cut from the middle: " <>
          "the first and last #{delimit(@keep)} of #{delimit(length)} are kept …]\n\n"

      {String.slice(text, 0, @keep) <> marker <> String.slice(text, -@keep, @keep), cut}
    end
  end

  # 12345 as "12,345".
  defp delimit(n) do
    n
    |> Integer.to_string()
    |> String.reverse()
    |> String.replace(~r/(\d{3})(?=\d)/, "\\1,")
    |> String.reverse()
  end
end

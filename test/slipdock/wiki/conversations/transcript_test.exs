defmodule Slipdock.Wiki.Conversations.TranscriptTest do
  @moduledoc """
  Trimming a transcript for its capture page (#4376): a Claude Code session
  file keeps what the person said, the replies and each tool call's name
  and short arguments, and drops tool results, file contents, thinking and
  the harness's own events; a chat as plain text is kept as written; over
  60,000 characters the first and last 30,000 stay, with the cut said.
  """
  use ExUnit.Case, async: true

  alias Slipdock.Wiki.Conversations.Transcript

  @fixtures Path.expand("../../../support/fixtures/conversations", __DIR__)

  defp fixture(name), do: File.read!(Path.join(@fixtures, name))

  describe "a Claude Code session file" do
    setup do
      %{trimmed: Transcript.trim(fixture("claude_code.jsonl"))}
    end

    test "keeps the person's messages and the replies, in order, under who said them", %{
      trimmed: t
    } do
      assert t.format == :jsonl
      assert t.cut == 0

      assert t.text =~
               "**User:** Please make the retry limit three, not five. We decided five was too many."

      assert t.text =~ "**Assistant:** I'll find where the limit is set."
      assert t.text =~ "It's `@max_retries` in `lib/retry.ex`. Changing it."
      assert t.text =~ "Done: the limit is three now, and the tests pass."
      assert t.text =~ "**User:** Thanks. Keep it at three from now on.\n\n[image]"
      assert t.text =~ "**Assistant:** Noted."

      order =
        for said <- ["Please make", "I'll find", "Changing it", "Done: the limit", "Thanks."],
            do: :binary.match(t.text, said) |> elem(0)

      assert order == Enum.sort(order)
    end

    test "one speaker's events in a row are one turn", %{trimmed: t} do
      # The first reply is five events (thinking, text, three tool calls
      # with their results between): one label, not five.
      assert length(String.split(t.text, "**User:**")) - 1 == 2
      assert length(String.split(t.text, "**Assistant:**")) - 1 == 2
    end

    test "keeps each tool call's name and short arguments", %{trimmed: t} do
      assert t.text =~ "→ Grep(output_mode: content, path: lib, pattern: max_retries)"
      assert t.text =~ "→ Read(file_path: /work/demo/lib/retry.ex)"

      assert t.text =~
               "→ Bash(command: mix test test/retry_test.exs, description: Run the retry tests, timeout: 120000)"

      assert t.text =~ "→ Task(description: Check other limits"
    end

    test "shows a file's contents in a call by their size alone", %{trimmed: t} do
      assert t.text =~
               "→ Edit(file_path: /work/demo/lib/retry.ex, new_string: (30 chars), " <>
                 "old_string: (30 chars), replace_all: false)"

      assert t.text =~
               "→ Write(content: (51 chars), file_path: /work/demo/test/retry_test.exs)"

      refute t.text =~ "EDIT TEXT"
      refute t.text =~ "WRITTEN FILE CONTENTS"
    end

    test "drops tool results, file contents read, thinking and the harness's events", %{
      trimmed: t
    } do
      for gone <- [
            "TOOL OUTPUT",
            "READ FILE CONTENTS",
            "PRIVATE THINKING",
            "REDACTED THINKING",
            "SIDECHAIN AGENT TALK",
            "SYSTEM REMINDER TEXT",
            "LOCAL COMMAND OUTPUT",
            "command-name",
            "SESSION SUMMARY LINE",
            "File created successfully",
            "3 tests, 0 failures"
          ] do
        refute t.text =~ gone, "#{inspect(gone)} was kept"
      end
    end

    test "takes its first and last times from the events", %{trimmed: t} do
      assert t.started == ~U[2026-12-03 14:10:01.000Z]
      assert t.ended == ~U[2026-12-03 14:12:30.000Z]
    end

    test "is far shorter than the file" do
      raw = fixture("claude_code.jsonl")
      assert String.length(Transcript.trim(raw).text) * 10 < String.length(raw)
    end
  end

  describe "a chat as plain text" do
    test "is kept as written, line endings and blank runs tidied" do
      t = Transcript.trim(fixture("chat.txt"))

      assert t.format == :text
      assert t.started == nil and t.ended == nil

      assert t.text ==
               "Human: Can you help me plan the garden for spring?\n\n" <>
                 "Assistant: Of course. What grows well where you are?\n\n" <>
                 "Human: Tomatoes did well last year. I've decided to skip courgettes this time.\n\n" <>
                 "Assistant: Then tomatoes along the south fence, and no courgettes."
    end

    test "JSON lines that aren't a conversation's events are plain text" do
      raw = ~s({"level":"info","msg":"started"}\n{"level":"warn","msg":"slow"})
      assert %{format: :text, text: ^raw} = Transcript.trim(raw)
    end

    test "text that isn't UTF-8 is read as Latin-1, not refused" do
      assert Transcript.trim(<<"caf", 0xE9>>).text == "café"
    end
  end

  describe "the 60,000-character cap" do
    test "keeps the first and last 30,000 and says what was cut" do
      head = String.duplicate("a", 30_000)
      middle = String.duplicate("m", 12_345)
      tail = String.duplicate("z", 30_000)

      t = Transcript.trim(head <> middle <> tail)

      assert t.cut == 12_345
      assert String.starts_with?(t.text, head <> "\n\n[…")
      assert String.ends_with?(t.text, "…]\n\n" <> tail)
      refute t.text =~ "mm"

      assert t.text =~
               "[… 12,345 characters cut from the middle: " <>
                 "the first and last 30,000 of 72,345 are kept …]"
    end

    test "counts characters, not bytes" do
      text = String.duplicate("é", 60_000)
      assert %{cut: 0, text: ^text} = Transcript.trim(text)

      t = Transcript.trim(text <> "é")
      assert t.cut == 1
      assert t.text =~ "1 characters cut"
    end

    test "60,000 exactly is kept whole" do
      text = String.duplicate("x", Transcript.cap())
      assert %{cut: 0, text: ^text} = Transcript.trim(text)
    end

    test "applies to what is left of a session file, not to the file" do
      # A file of 200,000 characters that is mostly tool output trims to
      # well under the cap, and nothing is cut.
      result = %{
        "type" => "user",
        "message" => %{
          "content" => [
            %{"type" => "tool_result", "content" => String.duplicate("o", 200_000)}
          ]
        }
      }

      said = %{"type" => "user", "message" => %{"content" => "Keep this."}}
      raw = Enum.map_join([said, result], "\n", &Jason.encode!/1)

      assert %{cut: 0, text: "**User:** Keep this."} = Transcript.trim(raw)
    end
  end

  describe "tool_call/2" do
    test "cuts a long value, puts it on one line and leaves out a nested one" do
      line =
        Transcript.tool_call("Bash", %{
          "command" => "echo one\necho two " <> String.duplicate("x", 200),
          "env" => %{"A" => "1"}
        })

      assert line =~ "→ Bash(command: echo one echo two xxx"
      assert line =~ "…)"
      refute line =~ "env"
      assert String.length(line) < 120
    end

    test "a call with no arguments" do
      assert Transcript.tool_call("ExitPlanMode", nil) == "→ ExitPlanMode()"
    end
  end
end

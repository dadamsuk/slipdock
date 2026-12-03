[Slipdock — the manual](../manual.md)

## Quick notes

**Quick note instead** in the quick add box (on a laptop), the pencil at the top
right (on a tablet), `Shift-Alt-N`, or **Quick note** in the phone's menu opens a box
to write in, on any page. **Save** (or `Ctrl-Enter`) files it in your wiki and shows
where it went, with a link to the page; the box empties, ready for the next one.

- **The name** is `YYYY-MM-DD HH.MM` in your own timezone, then a few words the AI model
  takes from what you wrote: `2026-10-30 15.39 Printers banner call`.
- **The place** is the folder of your wiki the model thinks fits best, by what the note is
  about. It may add one new folder beneath an existing one, never a new top-level folder, and
  only somewhere you can write. If its first answer can't be used it is asked once more.
- **Your settings** (Account → Preferences → Quick notes) pick a location in your wiki.
  The location is where a note goes when the model can't place it, and the save says so.
  With nothing set, it is the top of your Knowledge Base.
- **No model, or one that fails:** the note is still saved, at your location, named after
  its first words.
- Closing the box keeps what you typed until you leave the page, and a failed save keeps it too.

From a shell, `slipdock note ring the printers` (or `--body -` to read stdin); `POST
/api/notes {text}` and the `quick_note` MCP tool do the same.

### Captured conversations

A conversation can be kept in your Knowledge Base as one page per session, so
what was decided in it can be read again after the session is gone: a Claude Code
session (its JSONL file) or a chat copied out as plain text. The server trims it
first. It keeps what you said, the assistant's replies, and each tool call's name
with its short arguments (`→ Bash(command: mix test)`); it drops tool results, the
contents of files read or written (shown by their size), the assistant's thinking,
and the harness's own messages. A trimmed transcript over 60,000 characters keeps
its first and last 30,000, with a line between them saying how much was cut.

- **The place** is `Conversations/YYYY-MM/` in your Knowledge Base.
- **The name** is `YYYY-MM-DD HH.MM <source> <project or chat> <short id>`, in your own
  timezone, from when the session started: `2026-12-03 14.10 code slipdock 5f0c2a7e`.
- **The front matter** says what it is: `source` (`code` or `chat`), `session_id`,
  `project`, `started`, `ended` (UTC; a session file's own first and last times when
  not sent) and `extraction: pending`, for whatever reads the page next.
- **The same session again** (a hook that runs before a compaction and again at the
  end) replaces the page's text as a new revision, sets `extraction: pending` again,
  and leaves its title, folder and any other front matter as they were. The same text
  again changes nothing.
- **Each new or changed page queues its extraction**: one job in your Knowledge Base's
  `memory` [runner pool](runners.md), kind `memory`, whose prompt is the
  page's code and nothing else. A capture while that job is still waiting queues nothing
  more (it will read the page as it is then); once a runner has taken it, the next change
  queues another. The same text again queues none.
- **It needs only write on your Knowledge Base**, so a hook's token can be limited to
  that one board (Account → API tokens); a read-only token is refused.

From a shell, `slipdock capture --file <path> --source code --session <id>` (`--project`,
`--started`, `--ended` optional; `--file -` reads stdin), which is what a Claude Code
hook runs. `POST /api/conversations {transcript, source, session_id}` and the
`capture_conversation` MCP tool do the same, and answer with the page's `code`, `title`,
`status` (`created`, `updated` or `unchanged`) and `job`, its extraction job (nil when
unchanged).

---

← [On a phone](on-a-phone.md) · [Contents](../manual.md) · [AI tools beside a page](ai-tools-beside-a-page.md) →

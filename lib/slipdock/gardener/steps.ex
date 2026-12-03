defmodule Slipdock.Gardener.Steps do
  @moduledoc """
  The fixed vocabulary a gardener suggestion is written in (W-1807), and how
  each step is applied and undone.

  A step is a string-keyed map with an `"op"`:

    * `complete` `%{"card"}` – mark it complete
    * `move` `%{"card", "column"}` – into that list; `"index"` (default the
      top) is where in it
    * `archive` `%{"card"}` or `%{"page"}` – put it away
    * `link_duplicate` `%{"card", "other"}` – link `card` as a duplicate of `other`
    * `flag` `%{"card", "flag"}` – set a flag
    * `comment` `%{"card", "body"}` or `%{"page", "body"}` – comment on the
      card or the page, as the person applying it (a page comment is how the
      handbook hygiene checks ask on the handbook's Index, #1790)
    * `snooze` `%{"card", "until"}` – snooze it (a date, or a phrase quick add reads)
    * `redate` `%{"card", "due"}` – give it a new due date (ISO 8601, or nil)
    * `rewrite_link` `%{"page", "from", "to"}` – point `[[from]]` at `[[to]]`
    * `file_page` `%{"page", "folder"}` – into that folder (nil: out of any)
    * `edit_section` `%{"page", "section", "body", "base"}` – replace one
      section of a page (a heading path, as `slipdock page section` takes)
      with `body`, as `Slipdock.Wiki.replace_section/4` would, keeping
      its heading. `base` is `section_hash/1` of the section as the
      proposal saw it, and `base_text` the section itself. One that has
      changed since is merged, the proposal's own lines laid over what is
      there now, and refused only where both changed the same lines, so a
      stale proposal never overwrites what somebody wrote after it (#1788,
      #2772; `section_edit/2`)
    * `add_line` `%{"page", "line"}` – append one line to the page; and
      `supersede_line` `%{"page", "line", "old"}` – rewrite the one line
      that reads as `old` to `line`, noting `(previously: <old>, <date>)`:
      a memory fact (#4377, `line_edit/3`). Each is a revision of its own;
      undoing one (`remove_line`, `restore_line`) puts the page back as it
      was when nothing has changed since, else takes out or puts back only
      that line, and refuses once the line itself has gone

  A card id may be `"pick"`, with the candidates in `"from"`: the person
  chooses which when applying (`:keep` names the one that stays, so `"pick"`
  is the other, and an `"other"` of `"keep"` is the one kept) — how a
  duplicate's loser is chosen.

  Every step goes through the ordinary `Slipdock.Boards`, `Slipdock.Wiki`
  and `Slipdock.Snooze` functions, so activity, automations and permissions
  are what they always are. Applying one returns the steps that undo it —
  the same vocabulary plus `reopen`, `restore`, `unlink`, `unflag`,
  `uncomment`, `wake` and `set_body` — each carrying what it expects to find,
  so undoing after somebody has moved on refuses rather than clobbering.
  """

  import Ecto.Query

  alias Slipdock.Access
  alias Slipdock.Boards
  alias Slipdock.Boards.{Card, CardLink, Column, Comment}
  alias Slipdock.Repo
  alias Slipdock.Wiki
  alias Slipdock.Wiki.Page

  @ops ~w(complete move archive link_duplicate flag comment snooze redate rewrite_link file_page edit_section
          add_line supersede_line)

  @doc "The ops a proposal may use."
  def ops, do: @ops

  @doc """
  Resolves `"pick"` in `steps` with `keep` (the card that stays). Steps with
  no pick come back as they are. `{:ok, steps}`, or `{:error, reason}` when
  a pick is needed and `keep` isn't one of its candidates.
  """
  def resolve_picks(steps, keep) do
    Enum.reduce_while(steps, {:ok, []}, fn step, {:ok, acc} ->
      case step do
        %{"card" => "pick", "from" => from} ->
          keep = to_int(keep)

          if Enum.member?(from, keep) do
            [other] = from -- [keep]

            step =
              step
              |> Map.put("card", other)
              |> then(&if(&1["other"] == "keep", do: Map.put(&1, "other", keep), else: &1))
              |> Map.delete("from")

            {:cont, {:ok, [step | acc]}}
          else
            {:halt,
             {:error, "say which card to keep: one of #{Enum.map_join(from, ", ", &"##{&1}")}"}}
          end

        step ->
          {:cont, {:ok, [step | acc]}}
      end
    end)
    |> case do
      {:ok, steps} -> {:ok, Enum.reverse(steps)}
      error -> error
    end
  end

  @doc "Whether `steps` still have a `\"pick\"` in them."
  def needs_pick?(steps), do: Enum.any?(steps, &match?(%{"card" => "pick"}, &1))

  @doc """
  Whether `user` may take every step: write access to each card and page
  they touch. `:ok` or `{:error, :forbidden}`.
  """
  def authorize(steps, user) do
    allowed? =
      Enum.all?(steps, fn step ->
        Enum.all?(subjects(step), fn
          {:card, id} -> with_card(id, &Access.can_write?(Access.card_permission(user, &1)))
          {:page, id} -> with_page(id, &Access.can_write?(Access.page_permission(user, &1)))
        end)
      end)

    if allowed?, do: :ok, else: {:error, :forbidden}
  end

  defp with_card(id, fun), do: (card = Repo.get(Card, id)) && fun.(card)
  defp with_page(id, fun), do: (page = Repo.get(Page, id)) && fun.(page)

  @doc "The cards and pages a step touches, as `{:card, id}` / `{:page, id}`."
  def subjects(step) do
    cards = for k <- ["card", "other"], id = step[k], is_integer(id), do: {:card, id}
    pages = for id <- [step["page"]], is_integer(id), do: {:page, id}
    cards ++ pages
  end

  @doc """
  Takes `steps` in order, as `user`. `{:ok, inverse}` — the steps that undo
  them all, already in the order to run them — or `{:error, reason}`, after
  undoing whatever had already been done.
  """
  def apply_all(steps, user) do
    Enum.reduce_while(steps, {:ok, []}, fn step, {:ok, done} ->
      case apply_step(step, user) do
        {:ok, inverse} ->
          {:cont, {:ok, inverse ++ done}}

        {:error, reason} ->
          _ = undo_all(done, user, force: true)
          {:halt, {:error, reason}}
      end
    end)
  end

  @doc """
  Runs inverse steps (from `apply_all/2`) in order, as `user`. Each first
  checks that what it undoes is still as it was left, and the whole undo is
  refused, before anything is changed, when one isn't: `{:error, reason}`.
  `force: true` skips that, for unwinding a half-applied suggestion.
  """
  def undo_all(inverse, user, opts \\ []) do
    with :ok <- if(opts[:force], do: :ok, else: check_all(inverse)) do
      Enum.reduce_while(inverse, :ok, fn step, :ok ->
        case apply_step(step, user) do
          {:ok, _} -> {:cont, :ok}
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)
    end
  end

  defp check_all(inverse) do
    Enum.reduce_while(inverse, :ok, fn step, :ok ->
      case expect(step) do
        :ok -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  ## Applying -------------------------------------------------------------------

  defp apply_step(%{"op" => "complete", "card" => id}, user) do
    with {:ok, card} <- card(id) do
      if card.completed do
        {:ok, []}
      else
        with {:ok, _} <- Boards.Cards.update_card(card, %{"completed" => true}, by: user),
             do: {:ok, [%{"op" => "reopen", "card" => id}]}
      end
    end
  end

  defp apply_step(%{"op" => "reopen", "card" => id}, user) do
    with {:ok, card} <- card(id),
         {:ok, _} <- Boards.Cards.update_card(card, %{"completed" => false}, by: user),
         do: {:ok, []}
  end

  defp apply_step(%{"op" => "move", "card" => id, "column" => column_id} = step, _user) do
    with {:ok, card} <- card(id),
         {:ok, column} <- column(column_id) do
      from = card.column_id
      index = index_in(card)

      case Boards.Cards.move_card_to_index(card, column, step["index"] || :top,
             actor: Slipdock.Actor.automation()
           ) do
        :ok ->
          {:ok,
           [
             %{
               "op" => "move",
               "card" => id,
               "column" => from,
               "index" => index,
               "expect" => column_id
             }
           ]}

        {:error, :wrong_board} ->
          {:error, "that list is on another board"}
      end
    end
  end

  defp apply_step(%{"op" => "archive", "card" => id}, _user) do
    with {:ok, card} <- card(id) do
      if card.archived_at do
        {:ok, []}
      else
        with {:ok, _} <- Boards.Cards.archive_card(card),
             do: {:ok, [%{"op" => "restore", "card" => id}]}
      end
    end
  end

  defp apply_step(%{"op" => "archive", "page" => id}, _user) do
    with {:ok, page} <- page(id) do
      if page.archived_at do
        {:ok, []}
      else
        with {:ok, _} <- Wiki.archive_page(page), do: {:ok, [%{"op" => "restore", "page" => id}]}
      end
    end
  end

  defp apply_step(%{"op" => "restore", "card" => id}, _user) do
    with {:ok, card} <- card(id), {:ok, _} <- Boards.Cards.unarchive_card(card), do: {:ok, []}
  end

  defp apply_step(%{"op" => "restore", "page" => id}, _user) do
    with {:ok, page} <- page(id), {:ok, _} <- Wiki.unarchive_page(page), do: {:ok, []}
  end

  defp apply_step(%{"op" => "link_duplicate", "card" => id, "other" => other_id}, _user) do
    with {:ok, card} <- card(id),
         {:ok, other} <- card(other_id),
         {:ok, link} <- Boards.Links.add_link(card, other, "duplicates"),
         do: {:ok, [%{"op" => "unlink", "link" => link.id}]}
  end

  defp apply_step(%{"op" => "unlink", "link" => id}, _user) do
    case Repo.get(CardLink, id) do
      nil -> {:ok, []}
      link -> with {:ok, _} <- Boards.Links.remove_link(link), do: {:ok, []}
    end
  end

  defp apply_step(%{"op" => "flag", "card" => id, "flag" => flag}, user) do
    with {:ok, card} <- card(id) do
      if Enum.member?(card.flags, flag) do
        {:ok, []}
      else
        with {:ok, _} <-
               Boards.Cards.update_card(card, %{"flags" => card.flags ++ [flag]}, by: user),
             do: {:ok, [%{"op" => "unflag", "card" => id, "flag" => flag}]}
      end
    end
  end

  defp apply_step(%{"op" => "unflag", "card" => id, "flag" => flag}, user) do
    with {:ok, card} <- card(id),
         {:ok, _} <-
           Boards.Cards.update_card(card, %{"flags" => List.delete(card.flags, flag)}, by: user),
         do: {:ok, []}
  end

  defp apply_step(%{"op" => "comment", "page" => id, "body" => body}, user)
       when not is_nil(id) do
    with {:ok, page} <- page(id),
         {:ok, comment} <- Boards.Comments.add_comment(page, body, by: user),
         do: {:ok, [%{"op" => "uncomment", "comment" => comment.id}]}
  end

  defp apply_step(%{"op" => "comment", "card" => id, "body" => body}, user) do
    with {:ok, card} <- card(id),
         {:ok, comment} <- Boards.Comments.add_comment(card, body, by: user),
         do: {:ok, [%{"op" => "uncomment", "comment" => comment.id}]}
  end

  defp apply_step(%{"op" => "uncomment", "comment" => id}, _user) do
    case Repo.get(Comment, id) do
      nil -> {:ok, []}
      comment -> with {:ok, _} <- Boards.Comments.delete_comment(comment), do: {:ok, []}
    end
  end

  defp apply_step(%{"op" => "snooze", "card" => id, "until" => until}, user) do
    with {:ok, card} <- card(id) do
      case Slipdock.Snooze.snooze(card, user, until) do
        {:ok, _} -> {:ok, [%{"op" => "wake", "card" => id}]}
        {:error, reason} -> {:error, Slipdock.Snooze.error_message(reason)}
      end
    end
  end

  defp apply_step(%{"op" => "wake", "card" => id}, user) do
    with {:ok, card} <- card(id) do
      case Slipdock.Snooze.wake(card, by: user) do
        {:ok, _} -> {:ok, []}
        {:error, :not_snoozed} -> {:ok, []}
      end
    end
  end

  defp apply_step(%{"op" => "redate", "card" => id, "due" => due}, user) do
    with {:ok, card} <- card(id) do
      from = card.due_date && Date.to_iso8601(card.due_date)

      case Boards.Cards.update_card(card, %{"due_date" => due}, by: user) do
        {:ok, updated} ->
          to = updated.due_date && Date.to_iso8601(updated.due_date)
          {:ok, [%{"op" => "redate", "card" => id, "due" => from, "expect" => to}]}

        {:error, cs} ->
          {:error, describe_error(cs)}
      end
    end
  end

  defp apply_step(%{"op" => "rewrite_link", "page" => id, "from" => from, "to" => to}, user) do
    with {:ok, page} <- page(id) do
      body = rewrite(page.body, from, to)

      if body == page.body do
        {:error, "“#{page.title}” no longer links to [[#{from}]]"}
      else
        with {:ok, saved} <- save_body(page, body, user),
             do:
               {:ok,
                [
                  %{
                    "op" => "set_body",
                    "page" => id,
                    "body" => page.body,
                    "expect" => saved.content_hash
                  }
                ]}
      end
    end
  end

  defp apply_step(%{"op" => "set_body", "page" => id, "body" => body}, user) do
    with {:ok, page} <- page(id), {:ok, _} <- save_body(page, body, user), do: {:ok, []}
  end

  defp apply_step(%{"op" => "file_page", "page" => id, "folder" => folder_id}, user) do
    with {:ok, page} <- page(id) do
      from = page.folder_id

      case Wiki.update_page(page, %{"folder_id" => folder_id}, user: user, via: "gardener") do
        {:ok, _} ->
          {:ok, [%{"op" => "file_page", "page" => id, "folder" => from, "expect" => folder_id}]}

        {:error, reason} ->
          {:error, describe_error(reason)}
      end
    end
  end

  defp apply_step(%{"op" => "edit_section", "page" => id} = step, user) do
    with {:ok, page} <- page(id),
         {:ok, body, _how} <- section_edit(page, step),
         {:ok, saved} <- save_body(page, body, user) do
      {:ok,
       [
         %{
           "op" => "set_body",
           "page" => page.id,
           "body" => page.body,
           "expect" => saved.content_hash
         }
       ]}
    end
  end

  defp apply_step(%{"op" => op, "page" => id} = step, user)
       when op in ~w(add_line supersede_line) do
    with {:ok, page} <- page(id),
         {:ok, body, line} <- line_edit(page, step),
         {:ok, saved} <- save_body(page, body, user, line_message(op), page.content_hash) do
      {:ok, [line_inverse(op, page, saved, line, step)]}
    end
  end

  defp apply_step(%{"op" => op, "page" => id} = step, user)
       when op in ~w(remove_line restore_line) do
    with {:ok, page} <- page(id),
         {:ok, body} <- line_undo(page, step),
         {:ok, _} <- save_unless_same(page, body, user),
         do: {:ok, []}
  end

  defp apply_step(%{"op" => op}, _user), do: {:error, "unknown step “#{op}”"}
  defp apply_step(_step, _user), do: {:error, "a step needs an op"}

  @doc """
  The hash an `edit_section` step's `base` is: of the section's text,
  heading included, trailing blank lines aside.
  """
  def section_hash(text) when is_binary(text) do
    :crypto.hash(:sha256, String.trim_trailing(text))
    |> Base.encode16(case: :lower)
    |> binary_part(0, 16)
  end

  @doc "The `section_hash/1` of `path` on `page` now, or `{:error, reason}`."
  def current_section_hash(%Page{} = page, path) do
    with {:ok, text} <- section(page, path), do: {:ok, section_hash(text)}
  end

  defp section(page, path) do
    case Wiki.Section.read(page.body, path) do
      {:ok, text} -> {:ok, text}
      {:error, :not_found} -> {:error, "“#{page.title}” has no section “#{path}”"}
    end
  end

  @doc """
  What `page`'s body becomes when the `edit_section` `step` is applied:
  `{:ok, body, :clean}` when the section is still as the proposal saw it,
  `{:ok, body, :merged}` when it has changed since but in other lines (its
  own changes are laid over the section as it is now, #2772), or
  `{:error, sentence}` when it can't be applied.

  Merging needs the section as the proposal saw it: the step's
  `base_text`, filed with it since #2772, or for an older proposal the
  newest revision of the page whose section has the step's `base` hash.
  A step with `"merge" => false` (`Slipdock.Gardener.mergeable/2`: a
  check's, not a proposal's) is refused instead.
  """
  def section_edit(%Page{} = page, %{"section" => path, "body" => body} = step) do
    with {:ok, current} <- section(page, path) do
      base = step["base"]

      cond do
        is_nil(base) or section_hash(current) == base ->
          {:ok, new_body, _note} = Wiki.Section.replace(page.body, path, body)
          {:ok, new_body, :clean}

        step["merge"] == false ->
          {:error, stale(page, path)}

        true ->
          merge_section(page, path, current, step)
      end
    end
  end

  defp merge_section(page, path, current, step) do
    with {:ok, base_text} <- base_text(page, path, step),
         {:ok, base_body, _} <- Wiki.Section.replace(page.body, path, base_text),
         {:ok, proposed_body, _} <- Wiki.Section.replace(base_body, path, step["body"]),
         {:ok, proposed} <- Wiki.Section.read(proposed_body, path),
         {:ok, merged} <- Wiki.Merge3.merge_text(base_text, current, proposed),
         {:ok, new_body, _} <- Wiki.Section.replace(page.body, path, merged) do
      {:ok, new_body, :merged}
    else
      {:conflict, lines} ->
        {:error,
         "“#{page.title}” §#{path} has changed since this was proposed, in lines it changes " <>
           "too (#{conflict_words(lines)}): read it again and propose afresh"}

      _ ->
        {:error, stale(page, path)}
    end
  end

  defp stale(page, path),
    do:
      "“#{page.title}” §#{path} has changed since this was proposed: " <>
        "read it again and propose afresh"

  defp conflict_words(lines) do
    line = lines |> Enum.map(&String.trim/1) |> Enum.find(&(&1 != "")) || ""
    line = if String.length(line) > 60, do: String.slice(line, 0, 59) <> "…", else: line
    more = length(lines) - 1

    cond do
      line == "" -> "a blank line"
      more > 0 -> "“#{line}” and #{more} more"
      true -> "“#{line}”"
    end
  end

  # The section as the proposal saw it.
  defp base_text(page, path, %{"base" => base} = step) do
    with nil <- matching(step["base_text"], base),
         nil <- from_revisions(page, path, base) do
      :error
    else
      text when is_binary(text) -> {:ok, text}
    end
  end

  defp matching(text, base) when is_binary(text),
    do: if(section_hash(text) == base, do: text)

  defp matching(_text, _base), do: nil

  defp from_revisions(page, path, base) do
    page
    |> Wiki.list_revisions(200)
    |> Enum.find_value(fn revision ->
      case Wiki.Section.read(revision.body, path) do
        {:ok, text} -> matching(text, base)
        _ -> nil
      end
    end)
  end

  ## Lines (memory facts, #4377) -----------------------------------------------

  @doc """
  What `page`'s body becomes when the `add_line` or `supersede_line` `step`
  is applied: `{:ok, body, line}` with the line as written, or `{:error,
  sentence}` with nothing to write.

  An `add_line` appends its `line` at the end of the page, refused when the
  page has that line already. A `supersede_line` rewrites the one line that
  reads as its `old` (surrounding spaces aside) to its `line`, noting
  `(previously: <old>, <date>)` (`date`, default today), the old line's
  indent kept and its list marker left out of the note; refused when no
  line reads so any more, or more than one does, so it is never applied
  to some other line.
  """
  def line_edit(page, step, date \\ Date.utc_today())

  def line_edit(%Page{} = page, %{"op" => op} = step, date) do
    with :ok <- plain(page) do
      line_edit(op, page, page.body || "", step, date)
    end
  end

  defp line_edit("add_line", page, body, %{"line" => line}, _date) do
    line = String.trim(line)

    if Enum.any?(lines(body), &(String.trim(&1) == line)),
      do: {:error, "“#{page.title}” already has that line: “#{line}”"},
      else: {:ok, append_line(body, line), line}
  end

  defp line_edit("supersede_line", page, body, %{"line" => new, "old" => old}, date) do
    with {:ok, i} <- only_line(page, body, old) do
      lines = lines(body)
      was = Enum.at(lines, i)
      [indent] = Regex.run(~r/^\s*/u, was)

      line =
        indent <>
          String.trim(new) <>
          " (previously: #{unmarked(String.trim(was))}, #{Date.to_iso8601(date)})"

      {:ok, lines |> List.replace_at(i, line) |> Enum.join("\n"), line}
    end
  end

  defp line_edit(op, _page, _body, _step, _date), do: {:error, "#{op} needs a line"}

  # The index of the one line that reads as `old`, or why it can't be had.
  defp only_line(page, body, old) do
    old = String.trim(old)

    case for({l, i} <- Enum.with_index(lines(body)), String.trim(l) == old, do: i) do
      [i] ->
        {:ok, i}

      [] ->
        {:error,
         "“#{page.title}” no longer has the line this supersedes (“#{old}”): " <>
           "nothing was written. Read the page again and propose afresh"}

      many ->
        {:error,
         "“#{page.title}” has the line this supersedes (“#{old}”) #{length(many)} times: " <>
           "nothing was written, since it can't tell which"}
    end
  end

  @doc "Whether a memory fact may be written on `page`: not archived, not encrypted."
  def plain(%Page{} = page) do
    cond do
      page.archived_at ->
        {:error, "“#{page.title}” is archived"}

      page.encrypted or Wiki.Meld.encrypted?(page.body) ->
        {:error, "“#{page.title}” is encrypted"}

      true ->
        :ok
    end
  end

  defp lines(body), do: String.split(body, "\n")

  defp append_line(body, line) do
    case String.replace(body, ~r/\n+\z/, "") do
      "" -> line <> "\n"
      kept -> kept <> "\n" <> line <> "\n"
    end
  end

  # A line without its list marker (`- `, `* `, `+ `, `1. `), for the note.
  defp unmarked(line), do: String.replace(line, ~r/^(?:[-*+]|\d+[.)])\s+/u, "")

  defp line_message("add_line"), do: "memory fact: added a line"
  defp line_message("supersede_line"), do: "memory fact: superseded a line"

  # Undoing a line write: the body it had back when nothing has changed
  # since, else only that line taken out (an add) or put back (a supersede).
  defp line_inverse("add_line", page, saved, line, _step),
    do: %{
      "op" => "remove_line",
      "page" => page.id,
      "line" => line,
      "body" => page.body,
      "expect" => saved.content_hash
    }

  defp line_inverse("supersede_line", page, saved, line, step),
    do: %{
      "op" => "restore_line",
      "page" => page.id,
      "line" => line,
      "old" => old_line(page.body, step["old"]),
      "body" => page.body,
      "expect" => saved.content_hash
    }

  defp old_line(body, old) do
    old = String.trim(old)
    Enum.find(lines(body), &(String.trim(&1) == old))
  end

  defp line_undo(%Page{content_hash: hash}, %{"expect" => hash, "body" => body}),
    do: {:ok, body}

  defp line_undo(page, %{"op" => "remove_line", "line" => line}) do
    lines = lines(page.body || "")

    case lines |> Enum.with_index() |> Enum.filter(fn {l, _} -> l == line end) |> List.last() do
      nil -> {:error, line_gone(page, line)}
      {_, i} -> {:ok, lines |> List.delete_at(i) |> Enum.join("\n")}
    end
  end

  defp line_undo(page, %{"op" => "restore_line", "line" => line, "old" => old}) do
    lines = lines(page.body || "")

    case Enum.find_index(lines, &(&1 == line)) do
      nil -> {:error, line_gone(page, line)}
      i -> {:ok, lines |> List.replace_at(i, old) |> Enum.join("\n")}
    end
  end

  defp save_unless_same(%Page{body: body} = page, body, _user), do: {:ok, page}

  defp save_unless_same(page, body, user),
    do: save_body(page, body, user, "undid a memory fact", page.content_hash)

  defp line_gone(page, line),
    do: "“#{page.title}”: the line it wrote (“#{line}”) has been changed or removed since"

  defp save_body(page, body, user, message, base_hash) do
    opts = [
      user: user,
      via: "gardener",
      message: message,
      base_hash: base_hash,
      new_revision: true
    ]

    case Wiki.update_page(page, %{"body" => body}, opts) do
      {:ok, saved} -> {:ok, saved}
      {:error, reason} -> {:error, describe_error(reason)}
      {:error, :conflict, _} -> {:error, "the page changed while it was being saved"}
    end
  end

  defp save_body(page, body, user) do
    case Wiki.update_page(page, %{"body" => body}, user: user, via: "gardener") do
      {:ok, saved} -> {:ok, saved}
      {:error, reason} -> {:error, describe_error(reason)}
      {:error, :conflict, _} -> {:error, "the page changed while it was being saved"}
    end
  end

  defp describe_error(%Ecto.Changeset{} = cs), do: Slipdock.ChangesetErrors.message(cs)

  defp describe_error(reason) when is_binary(reason), do: reason
  defp describe_error(reason), do: inspect(reason)

  @doc """
  `body` with every `[[from]]` link pointing at `to` instead, keeping any
  `#heading` and `|label`. Matching ignores case, as resolving does.
  """
  def rewrite(body, from, to) when is_binary(body) do
    pattern = ~r/\[\[\s*#{Regex.escape(from)}\s*(?=[\]#|])/iu
    Regex.replace(pattern, body, "[[" <> to)
  end

  def rewrite(nil, _from, _to), do: nil

  ## What an undo expects -------------------------------------------------------

  defp expect(%{"op" => "reopen", "card" => id}) do
    with {:ok, card} <- card(id),
         do: if(card.completed, do: :ok, else: changed(card, "has been reopened since"))
  end

  defp expect(%{"op" => "move", "card" => id, "expect" => column_id}) do
    with {:ok, card} <- card(id) do
      if card.column_id == column_id,
        do: :ok,
        else: changed(card, "has been moved to another list since")
    end
  end

  defp expect(%{"op" => "redate", "card" => id, "expect" => due}) do
    with {:ok, card} <- card(id) do
      if (card.due_date && Date.to_iso8601(card.due_date)) == due,
        do: :ok,
        else: changed(card, "has been given another due date since")
    end
  end

  defp expect(%{"op" => "restore", "card" => id}) do
    with {:ok, card} <- card(id),
         do: if(card.archived_at, do: :ok, else: changed(card, "has been restored since"))
  end

  defp expect(%{"op" => "restore", "page" => id}) do
    with {:ok, page} <- page(id),
         do:
           if(page.archived_at,
             do: :ok,
             else: {:error, "“#{page.title}” has been restored since"}
           )
  end

  defp expect(%{"op" => "unflag", "card" => id, "flag" => flag}) do
    with {:ok, card} <- card(id),
         do:
           if(Enum.member?(card.flags, flag),
             do: :ok,
             else: changed(card, "has lost its #{flag} flag since")
           )
  end

  defp expect(%{"op" => "wake", "card" => id}) do
    with {:ok, card} <- card(id),
         do: if(card.snoozed_until, do: :ok, else: changed(card, "has woken since"))
  end

  defp expect(%{"op" => "set_body", "page" => id, "expect" => hash}) do
    with {:ok, page} <- page(id) do
      if page.content_hash == hash,
        do: :ok,
        else: {:error, "“#{page.title}” has been edited since"}
    end
  end

  defp expect(%{"op" => "file_page", "page" => id, "expect" => folder_id}) do
    with {:ok, page} <- page(id) do
      if page.folder_id == folder_id,
        do: :ok,
        else: {:error, "“#{page.title}” has been filed elsewhere since"}
    end
  end

  defp expect(%{"op" => op, "page" => id} = step) when op in ~w(remove_line restore_line) do
    with {:ok, page} <- page(id), {:ok, _body} <- line_undo(page, step), do: :ok
  end

  # Removing a link or a comment that has already gone is nothing to refuse.
  defp expect(_step), do: :ok

  defp changed(card, what), do: {:error, "card ##{card.id} “#{card.title}” #{what}"}

  ## Lookups --------------------------------------------------------------------

  defp card(id) do
    case Repo.get(Card, to_int(id)) do
      nil -> {:error, "card ##{id} has been deleted"}
      card -> {:ok, card}
    end
  end

  defp page(id) do
    case Repo.get(Page, to_int(id)) do
      nil -> {:error, "page ##{id} has been deleted"}
      page -> {:ok, page}
    end
  end

  defp column(id) do
    case Repo.get(Column, to_int(id)) do
      nil -> {:error, "that list has been deleted"}
      column -> {:ok, column}
    end
  end

  # Where the card sits in its list, counting pages placed there too, as
  # `Boards.Cards.move_card_to_index/3` counts.
  defp index_in(%Card{} = card) do
    card.column_id |> Boards.Columns.active_items() |> Enum.find_index(&(&1 == {:card, card.id}))
  end

  defp to_int(id) when is_integer(id), do: id

  defp to_int(id) when is_binary(id) do
    case Integer.parse(id) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp to_int(_), do: nil

  @doc false
  def touched_card_ids(steps) do
    steps
    |> Enum.flat_map(&subjects/1)
    |> Enum.flat_map(fn
      {:card, id} -> [id]
      _ -> []
    end)
  end

  @doc false
  def links_between(a, b) do
    from(l in CardLink,
      where: (l.from_id == ^a and l.to_id == ^b) or (l.from_id == ^b and l.to_id == ^a)
    )
    |> Repo.exists?()
  end
end

defmodule Slipdock.JsEmptyCatchRuleTest do
  @moduledoc """
  No silent `catch` in the browser code (#4309). A Keel scan found nine
  `catch (_e) {}` blocks under `assets/js` that dropped errors without a
  word; each was decided, and this keeps a new one from coming back.

  A `catch` whose body is empty fails. Where dropping the error is right,
  say why in a comment inside the body (`catch (_e) { /* why */ }`);
  otherwise surface it (`console.error` with context, or a fallback the
  person sees).
  """
  use ExUnit.Case, async: true

  # `catch`, an optional binding, and a body of nothing but whitespace.
  @empty_catch ~r/\bcatch\s*(?:\(\s*[\w$]*\s*\))?\s*\{\s*\}/

  defp sources do
    ["assets/js", "assets/codemirror", "assets/excalidraw"]
    |> Enum.flat_map(&Path.wildcard("#{&1}/**/*.{js,mjs,jsx,ts}"))
    |> Enum.reject(&String.contains?(&1, "node_modules"))
  end

  @doc false
  # The line numbers of each empty `catch` in `source`.
  def empty_catches(source) do
    for [{start, _}] <- Regex.scan(@empty_catch, source, return: :index) do
      source |> binary_part(0, start) |> String.split("\n") |> length()
    end
  end

  test "no browser module has an empty catch" do
    hits =
      for path <- sources(),
          n <- empty_catches(File.read!(path)),
          do: "#{path}:#{n}"

    assert sources() != []

    assert hits == [],
           "An empty catch drops the error silently (#4309). Say why in a comment " <>
             "inside it, or surface it with console.error or a fallback:\n" <>
             Enum.join(hits, "\n")
  end

  describe "the scan" do
    test "catches an empty catch, however it is spelt" do
      for source <- [
            "try { f() } catch (_e) {}",
            "try { f() } catch (_) { }",
            "try { f() } catch {}",
            "try {\n  f()\n} catch (e) {\n}\n",
            "try { f() } catch ($e) {}"
          ] do
        assert empty_catches(source) != [], "missed: #{source}"
      end
    end

    test "gives the line the catch is on" do
      assert empty_catches("a()\nb()\ntry { f() } catch (_e) {}\n") == [3]
    end

    test "passes a catch that says why, or does something" do
      for source <- [
            "try { f() } catch (_e) { /* not allowed */ }",
            "try { f() } catch (_e) {\n  // the caller treats null as no note\n}",
            "try { f() } catch (e) { console.error(\"x\", e) }",
            "try { f() } catch (_e) { return null }"
          ] do
        assert empty_catches(source) == [], "flagged: #{source}"
      end
    end
  end
end

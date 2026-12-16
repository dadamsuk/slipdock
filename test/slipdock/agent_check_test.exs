defmodule Slipdock.AgentCheckTest do
  # The edit hook (#4950): `tools/agent_check.sh`, which Claude Code runs after
  # an agent writes a file (`.claude/settings.json`), says in one line when the
  # file isn't formatted and is silent otherwise. Each test runs the script on
  # a throwaway repository of its own, given as `CLAUDE_PROJECT_DIR`.
  use ExUnit.Case, async: true

  @root Path.expand("../..", __DIR__)
  @script Path.join(@root, "tools/agent_check.sh")
  @settings Path.join(@root, ".claude/settings.json")

  @unformatted_ex "defmodule Foo do\ndef bar( x ),do: x\nend\n"
  @formatted_ex "defmodule Foo do\n  def bar(x), do: x\nend\n"

  @no_gofmt System.find_executable("gofmt") == nil && "gofmt is not installed"
  @no_node System.find_executable("node") == nil && "node is not installed"

  setup do
    dir =
      Path.join(System.tmp_dir!(), "agent_check_#{System.unique_integer([:positive])}")

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    write(dir, ".formatter.exs", ~s|[inputs: ["{config,lib,test}/**/*.{ex,exs}"]]\n|)
    write(dir, "cli/.formatter.exs", ~s|[inputs: ["{lib,test}/**/*.{ex,exs}"]]\n|)
    %{dir: dir}
  end

  describe "an Elixir file" do
    test "unformatted, under lib/: one line naming it and the fix, exit 2", %{dir: dir} do
      write(dir, "lib/foo.ex", @unformatted_ex)

      assert check(dir, "lib/foo.ex") ==
               {"`lib/foo.ex` is not formatted: run `mix format lib/foo.ex`\n", 2}
    end

    test "unformatted, under test/ and config/, given as a relative path", %{dir: dir} do
      write(dir, "test/foo_test.exs", @unformatted_ex)
      write(dir, "config/foo.exs", @unformatted_ex)

      assert {"`test/foo_test.exs` is not formatted" <> _, 2} =
               check(dir, "test/foo_test.exs", relative: true)

      assert {"`config/foo.exs` is not formatted" <> _, 2} = check(dir, "config/foo.exs")
    end

    test "unformatted, in the CLI: formatted from cli/ with its own config", %{dir: dir} do
      write(dir, "cli/lib/foo.ex", @unformatted_ex)

      assert check(dir, "cli/lib/foo.ex") ==
               {"`cli/lib/foo.ex` is not formatted: run `cd cli && mix format lib/foo.ex`\n", 2}
    end

    test "formatted: no output, exit 0", %{dir: dir} do
      write(dir, "lib/foo.ex", @formatted_ex)
      write(dir, "cli/lib/foo.ex", @formatted_ex)

      assert check(dir, "lib/foo.ex") == {"", 0}
      assert check(dir, "cli/lib/foo.ex") == {"", 0}
    end

    test "that doesn't parse: left to the compiler, no output", %{dir: dir} do
      write(dir, "lib/foo.ex", "defmodule Foo do\n")

      assert check(dir, "lib/foo.ex") == {"", 0}
    end

    test "with mix missing: no output, exit 0", %{dir: dir} do
      write(dir, "lib/foo.ex", @unformatted_ex)

      assert check(dir, "lib/foo.ex", path: "/usr/bin:/bin") == {"", 0}
    end

    test "in a project with formatter plugins or deps but no build: no output until built",
         %{dir: dir} do
      write(dir, "mix.exs", """
      defmodule Foo.MixProject do
        use Mix.Project
        def project, do: [app: :foo, version: "0.1.0"]
      end
      """)

      write(dir, ".formatter.exs", ~s|[import_deps: [], inputs: ["lib/**/*.ex"]]\n|)
      write(dir, "lib/foo.ex", @unformatted_ex)

      assert check(dir, "lib/foo.ex") == {"", 0}
      refute File.exists?(Path.join(dir, "_build"))

      File.mkdir_p!(Path.join(dir, "_build/#{Mix.env()}/lib"))
      assert {"`lib/foo.ex` is not formatted" <> _, 2} = check(dir, "lib/foo.ex")
    end
  end

  describe "a Go file under daemon/" do
    @tag skip: @no_gofmt
    test "unformatted: the gofmt line, exit 2; formatted: silent", %{dir: dir} do
      write(dir, "daemon/main.go", "package main\nfunc  main(){}\n")

      assert check(dir, "daemon/main.go") ==
               {"`daemon/main.go` is not formatted: run `gofmt -w daemon/main.go`\n", 2}

      write(dir, "daemon/main.go", "package main\n\nfunc main() {}\n")
      assert check(dir, "daemon/main.go") == {"", 0}
    end

    test "a check over the time limit: no output, exit 0", %{dir: dir} do
      stub = write(dir, "stub/gofmt", "#!/bin/sh\nexec sleep 30\n")
      File.chmod!(stub, 0o755)
      write(dir, "daemon/main.go", "package main\nfunc  main(){}\n")

      {micros, result} =
        :timer.tc(fn ->
          check(dir, "daemon/main.go",
            path: "#{Path.dirname(stub)}:/usr/bin:/bin",
            env: [{"AGENT_CHECK_TIMEOUT", "1"}]
          )
        end)

      assert result == {"", 0}
      assert micros < 10_000_000
    end
  end

  describe "a JavaScript file under assets/js/" do
    @tag skip: @no_node
    test "that doesn't parse: the error and node --check, exit 2; one that does: silent",
         %{dir: dir} do
      write(dir, "assets/js/foo.js", "let x = ;\n")

      assert {"`assets/js/foo.js` does not parse (SyntaxError" <> rest, 2} =
               check(dir, "assets/js/foo.js")

      assert rest =~ ~r/: run `node --check assets\/js\/foo.js`\n$/

      write(dir, "assets/js/foo.js", "let x = 1;\n")
      assert check(dir, "assets/js/foo.js") == {"", 0}
    end

    test "a check over the time limit is not a parse error: no output, exit 0", %{dir: dir} do
      stub = write(dir, "stub/node", "#!/bin/sh\nexec sleep 30\n")
      File.chmod!(stub, 0o755)
      write(dir, "assets/js/foo.js", "let x = ;\n")

      assert check(dir, "assets/js/foo.js",
               path: "#{Path.dirname(stub)}:/usr/bin:/bin",
               env: [{"AGENT_CHECK_TIMEOUT", "1"}]
             ) == {"", 0}
    end
  end

  describe "anything else" do
    test "a file outside the checked places, or outside the repository: silent", %{dir: dir} do
      write(dir, "README.md", "# Foo\n")
      write(dir, "priv/foo.ex", @unformatted_ex)
      write(dir, "assets/foo.js", "let x = ;\n")

      assert check(dir, "README.md") == {"", 0}
      assert check(dir, "priv/foo.ex") == {"", 0}
      assert check(dir, "assets/foo.js") == {"", 0}
      assert check(dir, "lib/missing.ex") == {"", 0}
      assert run(dir, ~s|{"tool_input":{"command":"ls"}}|) == {"", 0}
      assert run(dir, ~s|{"tool_input":{"file_path":"#{@script}"}}|) == {"", 0}
    end
  end

  test "the repository's settings run it after every Write, Edit and MultiEdit" do
    settings = @settings |> File.read!() |> Jason.decode!()

    assert [%{"matcher" => matcher, "hooks" => [hook]}] = settings["hooks"]["PostToolUse"]
    assert matcher |> String.split("|") |> Enum.sort() == ["Edit", "MultiEdit", "Write"]
    assert hook["command"] == ~s|"$CLAUDE_PROJECT_DIR"/tools/agent_check.sh|
    assert hook["timeout"] > 10
  end

  defp write(dir, path, content) do
    full = Path.join(dir, path)
    File.mkdir_p!(Path.dirname(full))
    File.write!(full, content)
    full
  end

  defp check(dir, path, opts \\ []) do
    file = if opts[:relative], do: path, else: Path.join(dir, path)
    input = Jason.encode!(%{tool_name: "Write", tool_input: %{file_path: file, content: "x"}})
    run(dir, input, opts)
  end

  defp run(dir, input, opts \\ []) do
    env =
      [{"CLAUDE_PROJECT_DIR", dir}] ++
        if(opts[:path], do: [{"PATH", opts[:path]}], else: []) ++ Keyword.get(opts, :env, [])

    System.cmd("sh", ["-c", ~s|printf '%s' "$1" \| "$2"|, "sh", input, @script],
      env: env,
      stderr_to_stdout: true
    )
  end
end

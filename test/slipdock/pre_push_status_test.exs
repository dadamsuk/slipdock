defmodule Slipdock.PrePushStatusTest do
  @moduledoc """
  The `pre_push` commit status (#4951): a passing `mix pre_push` records it on
  `HEAD` (mix.exs, `pre_push_record_status/1`), and a pull request's CI warns,
  without failing, when its head has none
  (`.github/scripts/pre-push-status.sh`, run by ci.yml's first job).
  """
  use ExUnit.Case, async: true

  import ExUnit.CaptureIO

  alias Slipdock.ThrowawayGit

  @root Path.expand("../..", __DIR__)
  @script Path.join(@root, ".github/scripts/pre-push-status.sh")
  @ci File.read!(Path.join(@root, ".github/workflows/ci.yml"))

  @sha "0123456789abcdef0123456789abcdef01234567"
  @tree "fedcba9876543210fedcba9876543210fedcba98"

  defp project, do: Mix.Project.get!()

  # A stand-in for `pre_push_cmd/2`: answers from `answers`, keyed by the
  # program and its first argument or two, else `{"", 0}`, and tells the test
  # process each call it was given.
  defp fake(answers) do
    me = self()

    fn program, argv ->
      send(me, {:cmd, program, argv})

      Map.get(answers, {program, Enum.take(argv, 2)}) ||
        Map.get(answers, {program, Enum.take(argv, 1)}, {"", 0})
    end
  end

  defp signed_in(extra \\ %{}) do
    Map.merge(
      %{
        {"git", ["rev-parse", "HEAD"]} => {@sha <> "\n", 0},
        {"git", ["stash", "create"]} => {"", 0},
        {"git", ["rev-parse", "HEAD^{tree}"]} => {@tree <> "\n", 0}
      },
      extra
    )
  end

  defp calls(acc \\ []) do
    receive do
      {:cmd, program, argv} -> calls([{program, argv} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp record(answers) do
    with_io(fn -> project().pre_push_record_status(fake(answers)) end)
  end

  describe "a passing mix pre_push" do
    test "posts context pre_push, state success, naming the tree, on HEAD" do
      assert {:posted, out} = record(signed_in())
      assert out =~ "recorded a pre_push status on 0123456"

      assert {"gh",
              [
                "api",
                "repos/{owner}/{repo}/statuses/" <> @sha,
                "--silent",
                "-f",
                "state=success",
                "-f",
                "context=pre_push",
                "-f",
                "description=passed on " <> @tree
              ]} in calls()
    end

    test "with uncommitted changes, names the tree it ran on, not HEAD's" do
      answers =
        signed_in(%{
          {"git", ["stash", "create"]} => {"aaaa111\n", 0},
          {"git", ["rev-parse", "aaaa111^{tree}"]} => {"bbbb222\n", 0}
        })

      assert {:posted, _} = record(answers)

      posted =
        Enum.find(
          calls(),
          &match?({"gh", ["api", "repos/{owner}/{repo}/statuses/" <> _ | _]}, &1)
        )

      assert {"gh", argv} = posted
      assert List.last(argv) == "description=passed on bbbb222"
    end

    test "without gh: one line, nothing posted, and it still passes" do
      assert {:not_recorded, out} = record(%{{"gh", ["auth"]} => {"", 127}})
      # not a doc: mix pre_push's own output
      assert out =~ "no commit status recorded: gh isn't installed or signed in"
      assert length(String.split(out, "\n", trim: true)) == 1
      assert calls() == [{"gh", ["auth", "status"]}]
    end

    test "with gh signed out: the same line" do
      assert {:not_recorded, out} =
               record(%{{"gh", ["auth"]} => {"You are not logged into any GitHub hosts.\n", 1}})

      # not a doc
      assert out =~ "gh isn't installed or signed in"
    end

    test "a refused post says why, and still passes" do
      answers =
        signed_in(%{
          {"gh", ["api", "repos/{owner}/{repo}/statuses/" <> @sha]} =>
            {"HTTP 403: Forbidden\n", 1}
        })

      assert {:not_recorded, out} = record(answers)
      assert out =~ "no commit status recorded: HTTP 403: Forbidden"
    end

    test "HEAD not pushed yet: a watcher posts it once it is, and says so" do
      answers =
        signed_in(%{
          {"gh", ["api", "repos/{owner}/{repo}/commits/" <> @sha]} => {"HTTP 422\n", 1}
        })

      assert {:watching, out} = record(answers)
      assert out =~ "0123456 isn't on GitHub yet"
      assert out =~ "posted when you push it"

      assert {"sh", ["-c", watcher, "pre_push_status", @sha, "passed on " <> @tree, "180", "10"]} =
               List.last(calls())

      assert watcher == project().pre_push_watcher()

      refute Enum.any?(
               calls(),
               &match?({"gh", ["api", "repos/{owner}/{repo}/statuses/" <> _ | _]}, &1)
             )
    end
  end

  describe "the watcher, really run with a stub gh" do
    setup do
      dir = ThrowawayGit.tmp_dir!("pre-push-watch")
      bin = Path.join(dir, "bin")
      File.mkdir_p!(bin)
      log = Path.join(dir, "gh.log")

      # Says the commit isn't there for the first `MISSES` looks, then that it is.
      File.write!(Path.join(bin, "gh"), """
      #!/bin/sh
      echo "$*" >> "#{log}"
      case "$2" in
        */commits/*)
          n=$(grep -c commits "#{log}")
          [ "$n" -gt "$MISSES" ] || exit 1
          ;;
      esac
      exit 0
      """)

      File.chmod!(Path.join(bin, "gh"), 0o755)
      %{dir: dir, path: bin <> ":" <> System.get_env("PATH"), log: log}
    end

    test "posts the status once the commit is on GitHub", ctx do
      assert watch(ctx, misses: 1, attempts: 3) == {"", 0}

      assert File.read!(ctx.log) ==
               "api repos/{owner}/{repo}/commits/#{@sha} --silent\n" <>
                 "api repos/{owner}/{repo}/commits/#{@sha} --silent\n" <>
                 "api repos/{owner}/{repo}/statuses/#{@sha} --silent -f state=success " <>
                 "-f context=pre_push -f description=passed on #{@tree}\n"
    end

    test "waits its interval between looks", ctx do
      {micros, _} = :timer.tc(fn -> watch(ctx, misses: 1, attempts: 3, interval: 1) end)
      assert micros >= 1_000_000
      assert File.read!(ctx.log) =~ "statuses"
    end

    test "gives up after its last look, posting nothing", ctx do
      assert watch(ctx, misses: 5, attempts: 2) == {"", 0}
      assert File.read!(ctx.log) |> String.split("\n", trim: true) |> length() == 2
      refute File.read!(ctx.log) =~ "statuses"
    end

    test "detached, it is the same loop in the background, with no output" do
      loop = project().pre_push_watcher(detach: false)
      assert project().pre_push_watcher() == "(\n" <> loop <> ") </dev/null >/dev/null 2>&1 &\n"
    end

    defp watch(ctx, opts) do
      misses = Keyword.fetch!(opts, :misses)
      attempts = Keyword.fetch!(opts, :attempts)
      interval = Keyword.get(opts, :interval, 0)
      argv = [@sha, "passed on #{@tree}", "#{attempts}", "#{interval}"]

      System.cmd(
        "sh",
        ["-c", project().pre_push_watcher(detach: false), "pre_push_status" | argv],
        cd: ctx.dir,
        env: [{"PATH", ctx.path}, {"MISSES", "#{misses}"}],
        stderr_to_stdout: true
      )
    end
  end

  describe "mix pre_push" do
    test "records the status once every step has passed" do
      me = self()
      record = fn -> send(me, :recorded) end

      run = fn task, _argv, _opts ->
        send(me, {:step, task})
        0
      end

      out = capture_io(fn -> project().pre_push([], run, fn -> :ok end, record) end)

      assert out =~ "all checks passed"
      {:messages, messages} = Process.info(self(), :messages)

      steps =
        for {"credo" = task, _} <- [List.last(project().pre_push_steps())], do: {:step, task}

      assert List.last(messages) == :recorded
      assert Enum.at(messages, -2) == hd(steps)
      assert Enum.count(messages, &(&1 == :recorded)) == 1
      assert length(messages) == length(project().pre_push_steps()) + 1
    end

    test "really records when run as the alias, and never under a test's own runner" do
      real = &Slipdock.MixProject.pre_push_record_status/0
      assert project().pre_push_recorder(nil, nil) == real
      refute project().pre_push_recorder(fn _, _, _ -> 0 end, nil) == real
      assert project().pre_push_recorder(fn _, _, _ -> 0 end, nil).() == :ok
      given = fn -> :given end
      assert project().pre_push_recorder(nil, given) == given
    end

    test "a failing step records nothing" do
      me = self()
      record = fn -> send(me, :recorded) end
      run = fn task, _argv, _opts -> if task == "credo", do: 8, else: 0 end

      capture_io(fn ->
        assert_raise Mix.Error, fn -> project().pre_push([], run, fn -> :ok end, record) end
      end)

      refute_received :recorded
    end
  end

  test "pre_push_cmd/2: a program that isn't installed is exit 127" do
    assert project().pre_push_cmd("no-such-program-4951", []) == {"", 127}
  end

  describe "the pull request's check (.github/scripts/pre-push-status.sh)" do
    setup do
      dir = ThrowawayGit.tmp_dir!("pre-push-status")
      {_, 0} = ThrowawayGit.git(dir, ["init", "-q"])
      File.write!(Path.join(dir, "a.txt"), "a\n")
      {_, 0} = ThrowawayGit.git(dir, ["add", "a.txt"])

      {_, 0} =
        ThrowawayGit.git(dir, [
          "-c",
          "user.name=Test",
          "-c",
          "user.email=test@example.com",
          "commit",
          "-q",
          "-m",
          "a"
        ])

      {sha, 0} = ThrowawayGit.git(dir, ["rev-parse", "HEAD"])
      {tree, 0} = ThrowawayGit.git(dir, ["rev-parse", "HEAD^{tree}"])
      bin = Path.join(dir, "bin")
      File.mkdir_p!(bin)
      %{dir: dir, bin: bin, sha: String.trim(sha), tree: String.trim(tree)}
    end

    # A stub gh that answers the statuses request for this repository and
    # commit with `body` (what `--jq` would leave), and anything else with exit 1.
    defp check(ctx, body, status \\ 0) do
      File.write!(Path.join(ctx.bin, "gh"), """
      #!/bin/sh
      [ "$1 $2" = "api repos/owner/repo/commits/#{ctx.sha}/statuses" ] || { echo "unexpected: $*"; exit 1; }
      printf '%s' '#{body}'
      exit #{status}
      """)

      File.chmod!(Path.join(ctx.bin, "gh"), 0o755)

      System.cmd(@script, [],
        cd: ctx.dir,
        env:
          ThrowawayGit.env() ++
            [
              {"PATH", ctx.bin <> ":" <> System.get_env("PATH")},
              {"HEAD", ctx.sha},
              {"GITHUB_REPOSITORY", "owner/repo"}
            ],
        stderr_to_stdout: true
      )
    end

    test "a head with no pre_push status: a warning annotation, and exit 0", ctx do
      assert check(ctx, "") ==
               {"::warning title=pre_push::no pre_push status on #{ctx.sha}: the static checks " <>
                  "were not run here or there. Run mix pre_push before you push.\n", 0}
    end

    test "a pre_push status naming the head's tree: no warning", ctx do
      assert {out, 0} = check(ctx, "passed on #{ctx.tree}\n")
      refute out =~ "::warning"
      assert out == "mix pre_push passed on #{ctx.sha} (tree #{ctx.tree})\n"
    end

    test "a pre_push status naming another tree: a warning, and exit 0", ctx do
      assert {"::warning title=pre_push::the pre_push status on " <> rest, 0} =
               check(ctx, "passed on #{@tree}\n")

      assert rest =~ "names another tree than its own (#{ctx.tree})"
    end

    test "statuses that can't be read: a warning saying so, and exit 0", ctx do
      assert {"::warning title=pre_push::couldn't read the commit statuses of " <> rest, 0} =
               check(ctx, "HTTP 403: Resource not accessible by integration", 1)

      assert rest =~ "HTTP 403"
    end
  end

  describe "ci.yml" do
    test "the first job runs the check on a pull request, and it can't fail the run" do
      [_, changes] = String.split(@ci, "\n  changes:\n", parts: 2)
      changes = changes |> String.split(~r/\n  [a-z][a-z0-9_-]*:\n/, parts: 2) |> hd()
      [_, step] = String.split(changes, "- name: pre_push status on the head\n", parts: 2)
      step = step |> String.split("\n\n", parts: 2) |> hd()

      assert step =~ "if: github.event_name == 'pull_request'"
      # Its script always exits 0; ci.yml lets no step fail quietly.
      refute step =~ "continue-on-error"
      assert step =~ "run: .github/scripts/pre-push-status.sh"
      assert step =~ "HEAD: ${{ github.event.pull_request.head.sha }}"
      assert step =~ "GH_TOKEN: ${{ github.token }}"
    end

    test "the changes job is the first job" do
      [_, jobs] = String.split(@ci, "\njobs:\n", parts: 2)
      assert [_, "changes"] = Regex.run(~r/^  ([a-z][a-z0-9_-]*):$/m, jobs)
    end
  end
end

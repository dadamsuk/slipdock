defmodule SlipdockCLI.MachinesTest do
  @moduledoc "`slipdock machines` / `machine …` (#2570): what each sends, and what it shows."
  # Sync: sets HOME and the SLIPDOCK_* variables, which are one environment
  # for the whole VM.
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias SlipdockCLI.{FakeServer, Machines}

  setup do
    home = Path.join(System.tmp_dir!(), "slipdock-machines-#{System.unique_integer([:positive])}")
    File.mkdir_p!(home)
    saved = Map.new(~w(HOME SLIPDOCK_URL SLIPDOCK_TOKEN KANBAN_TOKEN), &{&1, System.get_env(&1)})
    System.put_env("HOME", home)
    System.put_env("SLIPDOCK_TOKEN", "test-token")
    Enum.each(~w(SLIPDOCK_URL KANBAN_TOKEN), &System.delete_env/1)

    on_exit(fn ->
      Enum.each(saved, fn
        {k, nil} -> System.delete_env(k)
        {k, v} -> System.put_env(k, v)
      end)

      File.rm_rf!(home)
    end)

    :ok
  end

  defp serve(responses), do: System.put_env("SLIPDOCK_URL", FakeServer.start(responses))

  @machine %{
    "id" => 4,
    "name" => "build-box",
    "hostname" => "build-box",
    "os" => "linux",
    "arch" => "amd64",
    "fingerprint" => "SHA256:abc",
    "boards" => [3, 9],
    "state" => "enrolled",
    "enrolled_via" => "device_code",
    "enrolled_at" => "2026-11-09T02:00:00Z",
    "last_seen_at" => nil,
    "revoked_at" => nil
  }

  test "machines lists the account's machines" do
    serve([{200, JSON.encode!(%{"machines" => [@machine]})}])
    out = capture_io(fn -> Machines.run("machines", [], []) end)

    assert_received {:request, "GET", "/api/machines", _}
    assert out =~ ~r/#4\s+build-box\s+linux amd64\s+enrolled\s+3,9\s+never/
  end

  test "no machines says how to enrol one" do
    serve([{200, JSON.encode!(%{"machines" => []})}])
    assert capture_io(fn -> Machines.run("machine", ["ls"], []) end) =~ "slipdock-runner init"
  end

  test "machine show prints the machine in full" do
    serve([{200, JSON.encode!(%{"machine" => @machine})}])
    out = capture_io(fn -> Machines.run("machine", ["show", "4"], []) end)

    assert_received {:request, "GET", "/api/machines/4", _}
    assert out =~ "Machine #4 build-box"
    assert out =~ "Fingerprint: SHA256:abc"
    assert out =~ "by device_code"
    refute out =~ "Revoked:"
    refute out =~ "Load:"
  end

  test "machine show gives its load once the daemon reports it (#4733)" do
    vitals = %{"load1" => 2.5, "cpus" => 8, "mem_total_mb" => 1000, "mem_available_mb" => 250}
    m = Map.merge(@machine, %{"vitals" => vitals, "vitals_at" => "2026-12-12T12:00:00Z"})
    serve([{200, JSON.encode!(%{"machine" => m})}])
    out = capture_io(fn -> Machines.run("machine", ["show", "4"], []) end)

    assert out =~ "Load:        2.5 on 8 CPUs, memory 75% in use (at 2026-12-12T12:00:00Z)"
  end

  test "machine revoke deletes it and says the key is dead" do
    revoked = Map.merge(@machine, %{"state" => "revoked", "revoked_at" => "2026-11-09T03:00:00Z"})
    serve([{200, JSON.encode!(%{"machine" => revoked})}])
    out = capture_io(fn -> Machines.run("machine", ["revoke", "4"], []) end)

    assert_received {:request, "DELETE", "/api/machines/4", _}
    assert out =~ "revoked machine #4 build-box: its key no longer works"
  end

  test "machine enrol-key sends the boards and label, and prints the init line once" do
    serve([
      {201,
       JSON.encode!(%{
         "enrolment_key" => "sde_xyz",
         "valid_hours" => 24,
         "boards" => [3],
         "label" => "ci"
       })}
    ])

    out =
      capture_io(fn -> Machines.run("machine", ["enrol-key", "slipdock", "7"], label: "ci") end)

    assert_received {:request, "POST", "/api/machines/enrolment-keys", body}
    assert JSON.decode!(body) == %{"boards" => ["slipdock", "7"], "label" => "ci"}
    assert out =~ "slipdock-runner init --key sde_xyz"
    assert out =~ "24 hours"
    # The label is the machine's name (#2666).
    assert out =~ "The machine enrols as ci."
  end

  test "machine enrol-key without a label says the machine takes its hostname" do
    serve([
      {201, JSON.encode!(%{"enrolment_key" => "sde_xyz", "valid_hours" => 24, "label" => nil})}
    ])

    out = capture_io(fn -> Machines.run("machine", ["enrol-key", "slipdock"], []) end)
    assert out =~ "enrols under its hostname; --label names it"
    assert out =~ "machine rename <id> <name>"
  end

  test "machine rename patches the name, words joined, and says the hostname stays" do
    renamed = Map.merge(@machine, %{"name" => "Silver box"})
    serve([{200, JSON.encode!(%{"machine" => renamed})}])
    out = capture_io(fn -> Machines.run("machine", ["rename", "4", "Silver", "box"], []) end)

    assert_received {:request, "PATCH", "/api/machines/4", body}
    assert JSON.decode!(body) == %{"name" => "Silver box"}
    assert out =~ "machine #4 is now Silver box (hostname #{@machine["hostname"]})"
  end

  describe "machine boards (#3249)" do
    defp parse(argv) do
      {o, ["machine" | args], []} =
        OptionParser.parse(SlipdockCLI.wait_on(argv), strict: SlipdockCLI.switches())

      {args, o}
    end

    test "--add and --remove, repeatable, take a board each; --remove stays a switch elsewhere" do
      {args, o} =
        parse(~w(machine boards 4 --add 115 --add slipdock --remove 3))

      assert args == ["boards", "4"]
      assert Keyword.get_values(o, :add_board) == ["115", "slipdock"]
      assert Keyword.get_values(o, :remove_board) == ["3"]

      assert {:ok, :patch, "/machines/4", body, _} = Machines.plan(args, o)
      assert body == %{"add_boards" => ["115", "slipdock"], "remove_boards" => ["3"]}

      assert {[remove: true], [], []} =
               OptionParser.parse(SlipdockCLI.wait_on(["--remove"]),
                 strict: SlipdockCLI.switches()
               )
    end

    test "with neither it lists the boards; a change says what the ceiling lacks" do
      assert {:ok, :get, "/machines/4", _} = Machines.plan(["boards", "4"], [])

      changed =
        Map.merge(@machine, %{
          "boards" => [3, 9, 115],
          "ceiling_mismatch" => %{"missing" => [115], "extra" => []}
        })

      serve([{200, JSON.encode!(%{"machine" => changed})}])

      out =
        capture_io(fn -> Machines.run("machine", ["boards", "4"], add_board: "115") end)

      assert_received {:request, "PATCH", "/api/machines/4", body}
      assert JSON.decode!(body) == %{"add_boards" => ["115"], "remove_boards" => []}
      assert out =~ "machine #4 build-box serves boards 3, 9, 115"
      assert out =~ "not in the machine's ceiling yet: 115"
      assert out =~ "slipdock-runner boards add 115"
    end
  end

  test "machine enrolment shows the machine to check before approving" do
    enrolment = %{
      "hostname" => "build-box",
      "os" => "linux",
      "arch" => "arm64",
      "fingerprint" => "SHA256:abc",
      "client_ip" => "192.0.2.1",
      "state" => "pending"
    }

    serve([{200, JSON.encode!(%{"enrolment" => enrolment})}])
    out = capture_io(fn -> Machines.run("machine", ["enrolment", "BCDF-GHJK"], []) end)

    assert_received {:request, "GET", "/api/machines/enrolment?user_code=BCDF-GHJK", _}
    assert out =~ "Machine asking to enrol: build-box"
    assert out =~ "Fingerprint: SHA256:abc"
    assert out =~ "linux arm64"
    assert out =~ "slipdock machine approve"
  end

  test "machine approve sends the code and boards; refuse sends the code" do
    serve([
      {200, JSON.encode!(%{"enrolment" => %{"hostname" => "build-box", "state" => "approved"}})},
      {200, JSON.encode!(%{"enrolment" => %{"hostname" => "build-box", "state" => "refused"}})}
    ])

    out = capture_io(fn -> Machines.run("machine", ["approve", "BCDF", "slipdock", "4"], []) end)
    assert_received {:request, "POST", "/api/machines/enrolment/approve", body}
    assert JSON.decode!(body) == %{"user_code" => "BCDF", "boards" => ["slipdock", "4"]}
    assert out =~ "approved build-box"

    out = capture_io(fn -> Machines.run("machine", ["refuse", "BCDF"], []) end)
    assert_received {:request, "POST", "/api/machines/enrolment/refuse", body}
    assert JSON.decode!(body) == %{"user_code" => "BCDF"}
    assert out =~ "refused build-box"
  end

  describe "a machine's runners (#2572)" do
    test "add-runner sends the board, pool and typed config from the switches" do
      serve([
        {201,
         JSON.encode!(%{
           "runner" => %{"id" => 9, "name" => "build-box build", "config_version" => 1}
         })}
      ])

      out =
        capture_io(fn ->
          Machines.run("machine", ["add-runner", "4", "slipdock"],
            pool: "build",
            dir: "/srv/src/app",
            timeout_minutes: 30,
            permission_mode: "acceptEdits",
            executor: "me",
            before_hook: "fetch",
            worktree: false
          )
        end)

      assert_received {:request, "POST", "/api/machines/4/runners", body}

      assert JSON.decode!(body) == %{
               "board" => "slipdock",
               "pool" => "build",
               "config" => %{
                 "directory" => "/srv/src/app",
                 "timeout_minutes" => 30,
                 "permission_mode" => "acceptEdits",
                 "executor" => "me",
                 "before_hook" => "fetch",
                 "worktree" => "off"
               }
             }

      assert out =~ "added runner #9 build-box build (v1)"
    end

    test "add-runner prints what the runner's agent is open to (#3481)" do
      notice = "Anyone who can write or comment on a board a runner serves can steer its agent.\n"

      serve([
        {201,
         JSON.encode!(%{
           "runner" => %{"id" => 9, "name" => "b", "config_version" => 1},
           "notice" => notice
         })}
      ])

      out =
        capture_io(fn ->
          Machines.run("machine", ["add-runner", "4", "slipdock"], pool: "build", dir: "/srv/a")
        end)

      assert out =~ "added runner #9 b (v1)"
      assert out =~ "\n\n" <> notice
    end

    test "add-runner prints no notice when an older server sends none" do
      serve([
        {201, JSON.encode!(%{"runner" => %{"id" => 9, "name" => "b", "config_version" => 1}})}
      ])

      out =
        capture_io(fn ->
          Machines.run("machine", ["add-runner", "4", "slipdock"], pool: "build", dir: "/srv/a")
        end)

      assert out == "added runner #9 b (v1): the machine has it within seconds\n"
    end

    test "add-runner prints nothing more when the notice is empty" do
      serve([
        {201,
         JSON.encode!(%{
           "runner" => %{"id" => 9, "name" => "b", "config_version" => 1},
           "notice" => ""
         })}
      ])

      out =
        capture_io(fn ->
          Machines.run("machine", ["add-runner", "4", "slipdock"], pool: "build", dir: "/srv/a")
        end)

      assert out == "added runner #9 b (v1): the machine has it within seconds\n"
    end

    test "add-runner needs a pool and a directory" do
      assert {:error, "usage: " <> _} = Machines.plan(["add-runner", "4", "b"], pool: "x")
      assert {:error, "usage: " <> _} = Machines.plan(["add-runner", "4", "b"], dir: "/x")
    end

    test "add-runner and set-runner print the runner's warnings on stderr (#3482)" do
      warned = %{"id" => 9, "name" => "b", "config_version" => 2, "warnings" => ["Risky."]}

      serve([
        {201, JSON.encode!(%{"runner" => warned})},
        {200, JSON.encode!(%{"runner" => warned})}
      ])

      err =
        capture_io(:stderr, fn ->
          out =
            capture_io(fn ->
              Machines.run("machine", ["add-runner", "4", "b"], pool: "p", dir: "/srv/a")
            end)

          refute out =~ "Risky."
        end)

      assert err == "warning: Risky.\n"

      err =
        capture_io(:stderr, fn ->
          capture_io(fn ->
            Machines.run("machine", ["set-runner", "4", "9"],
              permission_mode: "bypassPermissions"
            )
          end)
        end)

      assert err == "warning: Risky.\n"
    end

    test "a runner with no warnings prints none" do
      serve([
        {200, JSON.encode!(%{"runner" => %{"id" => 9, "name" => "b", "config_version" => 3}})},
        {200,
         JSON.encode!(%{
           "runner" => %{"id" => 9, "name" => "b", "config_version" => 3, "warnings" => []}
         })}
      ])

      for _ <- 1..2 do
        err =
          capture_io(:stderr, fn ->
            capture_io(fn -> Machines.run("machine", ["set-runner", "4", "9"], model: "x") end)
          end)

        assert err == ""
      end
    end

    test "set-runner sends only what is given" do
      serve([
        {200, JSON.encode!(%{"runner" => %{"id" => 9, "name" => "b", "config_version" => 3}})}
      ])

      out =
        capture_io(fn ->
          Machines.run("machine", ["set-runner", "4", "9"], model: "sonnet", worktree: true)
        end)

      assert_received {:request, "PATCH", "/api/machines/4/runners/9", body}
      assert JSON.decode!(body) == %{"config" => %{"model" => "sonnet", "worktree" => "on"}}
      assert out =~ "runner #9 b is now v3"
    end

    test "set-runner moves a runner into a container: its image and network (#2577)" do
      serve([
        {200, JSON.encode!(%{"runner" => %{"id" => 9, "name" => "b", "config_version" => 4}})}
      ])

      capture_io(fn ->
        Machines.run("machine", ["set-runner", "4", "9"],
          executor: "container",
          image: "slipdock-agent:1",
          network: "off"
        )
      end)

      assert_received {:request, "PATCH", "/api/machines/4/runners/9", body}

      assert JSON.decode!(body) == %{
               "config" => %{
                 "executor" => "container",
                 "image" => "slipdock-agent:1",
                 "network" => "off"
               }
             }
    end

    test "pause-runner, resume-runner, rm-runner and update" do
      serve([
        {200, JSON.encode!(%{"runner" => %{"name" => "b", "paused" => true}})},
        {200, JSON.encode!(%{"runner" => %{"name" => "b", "paused" => false}})},
        {200, JSON.encode!(%{"removed" => %{"name" => "b"}})},
        {200, JSON.encode!(%{"machine" => %{"name" => "build-box"}})}
      ])

      out = capture_io(fn -> Machines.run("machine", ["pause-runner", "4", "b"], []) end)
      assert_received {:request, "POST", "/api/machines/4/runners/b/pause", _}
      assert out =~ "paused b: it takes no job until resumed"

      out = capture_io(fn -> Machines.run("machine", ["resume-runner", "4", "b"], []) end)
      assert_received {:request, "POST", "/api/machines/4/runners/b/resume", _}
      assert out =~ "b takes jobs again"

      out = capture_io(fn -> Machines.run("machine", ["rm-runner", "4", "b"], []) end)
      assert_received {:request, "DELETE", "/api/machines/4/runners/b", _}
      assert out =~ "removed b"

      out = capture_io(fn -> Machines.run("machine", ["update", "4"], []) end)
      assert_received {:request, "POST", "/api/machines/4/update", _}
      assert out =~ "asked build-box to update now"
    end

    test "setup-prompt prints the prompt alone, as the server wrote it (#2579)" do
      serve([{200, JSON.encode!(%{"prompt" => "Set up this machine.\n\n1. Check.\n"})}])

      out = capture_io(fn -> Machines.run("machine", ["setup-prompt", "4"], []) end)
      assert_received {:request, "GET", "/api/machines/4/setup-prompt", _}
      assert out == "Set up this machine.\n\n1. Check.\n"
      assert {:error, _} = Machines.plan(["setup-prompt"], [])
    end

    test "show prints the ceiling, the runners, a refusal with its limit, and the log" do
      machine =
        Map.merge(@machine, %{
          "ceiling" => %{
            "roots" => ["/srv/src"],
            "agents" => ["claude"],
            "max_permission_mode" => "acceptEdits",
            "max_timeout_minutes" => 60,
            "executors" => ["user"]
          },
          "runners" => [
            %{
              "id" => 9,
              "name" => "builder",
              "pool" => "build",
              "config" => %{
                "agent" => "claude",
                "directory" => "/srv/src/app",
                "permission_mode" => "acceptEdits",
                "executor" => "user"
              },
              "config_version" => 2,
              "accepted_version" => 1,
              "rejected_version" => 2,
              "rejection" => "timeout over the ceiling",
              "outside_ceiling" => ["timeout 240 minutes is over 60"],
              "paused" => false
            },
            %{
              "id" => 11,
              "name" => "boxed",
              "pool" => "build",
              "config" => %{
                "agent" => "claude",
                "directory" => "/srv/src/app",
                "permission_mode" => "acceptEdits",
                "executor" => "container",
                "image" => "slipdock-agent:1",
                "network" => "off"
              },
              "config_version" => 1,
              "accepted_version" => 1,
              "paused" => false
            },
            %{
              "id" => 10,
              "name" => "idle",
              "pool" => "x",
              "config" => %{},
              "config_version" => 1,
              "accepted_version" => 1,
              "paused" => true,
              "warnings" => ["Shared and unsandboxed."]
            }
          ],
          "changes" => [
            %{
              "at" => "2026-11-09T04:00:00Z",
              "runner" => "builder",
              "version" => 2,
              "outcome" => "rejected",
              "reason" => "timeout over the ceiling"
            },
            %{
              "at" => "2026-11-09T05:00:00Z",
              "runner" => "builder",
              "version" => 2,
              "outcome" => "worktree_pruned",
              "reason" => "worktree /srv/src/app-lanes/card-5 was removed"
            }
          ]
        })

      serve([{200, JSON.encode!(%{"machine" => machine})}])
      out = capture_io(fn -> Machines.run("machine", ["show", "4"], []) end)

      assert out =~ "idle: warning: Shared and unsandboxed."
      refute out =~ "builder: warning"
      assert out =~ "Max timeout: 60 minutes"

      assert out =~
               ~r/#9\s+builder\s+build\s+claude\s+\/srv\/src\/app\s+acceptEdits\s+user\s+rejected v2/

      assert out =~ ~r/#11\s+boxed.*container slipdock-agent:1 \(no network\)/
      assert out =~ ~r/#10\s+idle.*paused/
      assert out =~ "builder: v2 refused: timeout over the ceiling"
      assert out =~ "outside the ceiling: timeout 240 minutes is over 60"
      assert out =~ "builder v2 rejected: timeout over the ceiling"
      assert out =~ "builder pruned a worktree: worktree /srv/src/app-lanes/card-5 was removed"
    end

    test "machines lists the ones serving your boards after your own" do
      shared = Map.merge(@machine, %{"id" => 5, "name" => "their-box"})
      serve([{200, JSON.encode!(%{"machines" => [@machine], "shared" => [shared]})}])
      out = capture_io(fn -> Machines.run("machines", [], []) end)

      assert out =~ "Serving your boards"
      assert out =~ ~r/#5\s+their-box/
    end
  end

  describe "a runner's probe (#2580)" do
    @green %{
      "id" => 50,
      "status" => "done",
      "result" => "green",
      "finished_at" => "2026-11-09T05:00:00Z",
      "log" => "probe: green"
    }
    @red %{
      "id" => 51,
      "status" => "failed",
      "result" => "red",
      "finished_at" => "2026-11-09T05:01:00Z",
      "log" => "ok   directory: fine\nFAIL gh: gh is not signed in\n"
    }
    @pending %{"id" => 51, "status" => "queued", "result" => "pending"}

    test "probe sends it and says where its result goes" do
      serve([{201, JSON.encode!(%{"probe" => @pending})}])
      out = capture_io(fn -> Machines.run("machine", ["probe", "4", "builder"], []) end)

      assert_received {:request, "POST", "/api/machines/4/runners/builder/probe", _}
      assert out =~ "probe #51 sent: `slipdock machine show 4` has its result"
    end

    test "probe --wait follows it until it ends green" do
      serve([
        {201, JSON.encode!(%{"probe" => @pending})},
        {200, JSON.encode!(%{"probe" => %{@pending | "status" => "running"}})},
        {200, JSON.encode!(%{"probe" => @green})}
      ])

      out =
        capture_io(fn ->
          Machines.run("machine", ["probe", "4", "9"], wait: true, poll_ms: 1)
        end)

      assert_received {:request, "POST", "/api/machines/4/runners/9/probe", _}
      assert_received {:request, "GET", "/api/machines/4/runners/9/probe", _}
      assert_received {:request, "GET", "/api/machines/4/runners/9/probe", _}
      assert out =~ "probe #51 sent; waiting for it to end"
      assert out =~ "probe #50 passed  2026-11-09T05:00:00Z"

      assert Machines.plan(["probe", "4", "9"], wait: true) ==
               {:ok, :probe_wait, "/machines/4/runners/9/probe"}
    end

    test "a red probe is printed with its log; one that doesn't end in time says so" do
      out =
        capture_io(fn ->
          assert {:ok, :red} = Machines.await_probe(fn -> {:ok, %{"probe" => @red}} end, [])
        end)

      assert out =~ "probe #51 failed  2026-11-09T05:01:00Z"
      assert out =~ "\n  FAIL gh: gh is not signed in\n"

      assert {:error, "the probe hasn't ended yet" <> _} =
               Machines.await_probe(fn -> {:ok, %{"probe" => @pending}} end,
                 poll_ms: 1,
                 wait_ms: 5
               )

      assert {:error, "only the machine's owner changes it"} =
               Machines.await_probe(
                 fn -> {:error, 403, %{"error" => "only the machine's owner changes it"}} end,
                 []
               )

      assert {:error, "could not read the probe" <> _} =
               Machines.await_probe(fn -> {:error, :connect, :econnrefused} end, [])

      no_log = capture_io(fn -> Machines.probe_line(Map.put(@red, "log", "")) end)
      assert no_log =~ "no log was sent"
    end

    test "show gives each runner's probe, and a red one's log" do
      runner = fn id, name, probe ->
        %{
          "id" => id,
          "name" => name,
          "pool" => "b",
          "config" => %{},
          "config_version" => 1,
          "accepted_version" => 1,
          "probe" => probe
        }
      end

      machine =
        Map.put(@machine, "runners", [
          runner.(9, "greenie", @green),
          runner.(10, "reddie", @red),
          runner.(11, "never", nil),
          runner.(12, "waiting", @pending)
        ])

      serve([{200, JSON.encode!(%{"machine" => machine})}])
      out = capture_io(fn -> Machines.run("machine", ["show", "4"], []) end)

      assert out =~ ~r/#9\s+greenie.*green 2026-11-09T05:00:00Z/
      assert out =~ ~r/#10\s+reddie.*red 2026-11-09T05:01:00Z/
      assert out =~ ~r/#11\s+never.*never/
      assert out =~ ~r/#12\s+waiting.*queued/
      assert out =~ "reddie: probe #51 failed"
      assert out =~ "  FAIL gh: gh is not signed in"
      refute out =~ "greenie: probe"
    end
  end

  test "anything else is the usage: no board, no code, an unknown verb" do
    for args <- [
          ["enrol-key"],
          ["approve", "BCDF"],
          ["approve"],
          ["refuse"],
          ["rename"],
          ["rename", "4"],
          ["boards"],
          ["enrolment"],
          ["show"],
          ["probe", "4"],
          ["frobnicate"],
          []
        ] do
      assert {:error, "usage: slipdock machines" <> _} = Machines.plan(args, []), inspect(args)
    end

    assert {:ok, :post, _, %{"boards" => ["a"]} = body, _} =
             Machines.plan(["enrol-key", "a"], [])

    refute Map.has_key?(body, "label")
  end
end

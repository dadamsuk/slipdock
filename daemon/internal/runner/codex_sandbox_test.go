package runner

import (
	"encoding/json"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"github.com/dadamsuk/slipdock/daemon/internal/executor"
	"github.com/dadamsuk/slipdock/daemon/internal/machine"
)

// A codex job's sandbox and approval flags come from the runner's
// permission mode (#3487).

const codexNetwork = "arg=-c\narg=sandbox_workspace_write.network_access=true\n"

func TestACodexJobsSandboxComesFromItsPermissionMode(t *testing.T) {
	for mode, sandbox := range map[string]string{
		"plan":              "read-only",
		"default":           "workspace-write",
		"acceptEdits":       "workspace-write",
		"bypassPermissions": "danger-full-access",
	} {
		t.Run(mode, func(t *testing.T) {
			r := newRig(t, Config{Agent: "codex", Model: "o4", PermissionMode: mode})
			f := r.runJob(fakeJob{id: 140, kind: "codex", card: 1, prompt: "Do it"})
			if f.exit != 0 {
				t.Fatalf("finish = %+v, want exit 0", f)
			}
			saw := r.agentSaw()
			want := "arg=exec\narg=--sandbox\narg=" + sandbox + "\narg=-c\narg=approval_policy=\"never\"\n"
			if sandbox == "workspace-write" {
				want += codexNetwork
			}
			want += "arg=-m\narg=o4\narg=Do it\n"
			if !strings.Contains(saw, want) {
				t.Fatalf("mode %s: want codex run as\n%s\nit saw:\n%s", mode, want, saw)
			}
			if sandbox != "workspace-write" && strings.Contains(saw, "network_access") {
				t.Fatalf("mode %s: only workspace-write takes a network setting:\n%s", mode, saw)
			}
		})
	}
}

func TestACodexJobWithAModeThatHasNoSandboxIsRefused(t *testing.T) {
	for _, mode := range []string{"", "yolo", "BypassPermissions"} {
		r := newRig(t, Config{Agent: "codex"})
		r.w.Runner.Config.PermissionMode = mode
		f := r.runJob(fakeJob{id: 141, kind: "codex", card: 1, prompt: "Do it"})
		if saw := r.agentSaw(); saw != "" {
			t.Fatalf("mode %q: codex ran:\n%s", mode, saw)
		}
		if f.exit != 127 || f.status != "failed" || !strings.Contains(f.body, "no sandbox for permission mode") {
			t.Fatalf("mode %q: finish = %+v; want refused, saying why", mode, f)
		}
	}
}

func TestATiersPermissionModeReachesCodex(t *testing.T) {
	r := newRig(t, Config{Agent: "codex", PermissionMode: "bypassPermissions"})
	r.w.Tiers = map[string]machine.Tier{"owner": {}, "anyone": {MaxPermissionMode: "plan"}}
	r.runJob(fakeJob{id: 142, kind: "codex", card: 1, tier: "anyone", prompt: "Do it"})
	saw := r.agentSaw()
	if !strings.Contains(saw, "arg=--sandbox\narg=read-only\n") || strings.Contains(saw, "danger-full-access") {
		t.Fatalf("an anyone job held to plan runs codex read-only:\n%s", saw)
	}
}

func TestCodexUnderTheConfinedExecutor(t *testing.T) {
	for _, c := range []struct {
		mode, executor, goos string
		sandbox              string // "" for refused
	}{
		// macOS: Codex's sandbox-exec can't run inside confined's.
		{"plan", executor.Confined, "darwin", ""},
		{"default", executor.Confined, "darwin", ""},
		{"acceptEdits", executor.Confined, "darwin", ""},
		{"bypassPermissions", executor.Confined, "darwin", "danger-full-access"},
		// Linux: Landlock under Landlock.
		{"plan", executor.Confined, "linux", "read-only"},
		{"acceptEdits", executor.Confined, "linux", "workspace-write"},
		// Other executors on macOS keep Codex's own sandbox.
		{"plan", executor.Me, "darwin", "read-only"},
		{"acceptEdits", executor.User, "darwin", "workspace-write"},
		{"plan", executor.Container, "darwin", "read-only"},
		// No mode, no sandbox: refused anywhere.
		{"", executor.Me, "linux", ""},
		{"unknown", executor.Confined, "darwin", ""},
	} {
		flags, err := codexSandbox(c.mode, c.executor, c.goos)
		if c.sandbox == "" {
			if err == nil {
				t.Errorf("%s under %s on %s: %v; want refused", c.mode, c.executor, c.goos, flags)
			}
			continue
		}
		if err != nil || len(flags) < 4 || flags[0] != "--sandbox" || flags[1] != c.sandbox ||
			flags[2] != "-c" || flags[3] != `approval_policy="never"` {
			t.Errorf("%s under %s on %s: %v, %v; want --sandbox %s, never asking", c.mode, c.executor, c.goos, flags, err, c.sandbox)
		}
	}
	_, err := codexSandbox("acceptEdits", executor.Confined, "darwin")
	if err == nil || !strings.Contains(err.Error(), "bypassPermissions") {
		t.Fatalf("the refusal says what runs: %v", err)
	}
}

// The worker decides a codex job's sandbox from its own executor and OS:
// on macOS under confined, only bypassPermissions runs, with Codex's
// sandbox off.
func TestACodexJobUnderTheConfinedExecutorOnMacOS(t *testing.T) {
	for _, c := range []struct {
		mode, executor string
		sandbox        string // "" for refused
	}{
		{"acceptEdits", executor.Confined, ""},
		{"plan", executor.Confined, ""},
		{"bypassPermissions", executor.Confined, "danger-full-access"},
		{"acceptEdits", executor.Me, "workspace-write"},
	} {
		t.Run(c.mode+"/"+c.executor, func(t *testing.T) {
			r := newRig(t, Config{Agent: "codex", Model: "o4", PermissionMode: c.mode})
			me, err := executor.New(executor.Me, executor.Settings{GOOS: runtime.GOOS})
			if err != nil {
				t.Fatal(err)
			}
			r.w.Executor = named{me, c.executor}
			r.w.GOOS = "darwin"
			f := r.runJob(fakeJob{id: 143, kind: "codex", card: 1, prompt: "Do it"})
			saw := r.agentSaw()
			if c.sandbox == "" {
				if saw != "" {
					t.Fatalf("codex ran:\n%s", saw)
				}
				if f.exit != 127 || f.status != "failed" || !strings.Contains(f.body, "can't run inside the confined executor") {
					t.Fatalf("finish = %+v; want refused, saying why", f)
				}
				return
			}
			if f.exit != 0 || !strings.Contains(saw, "arg=exec\narg=--sandbox\narg="+c.sandbox+"\n") {
				t.Fatalf("finish = %+v; want codex run with --sandbox %s, it saw:\n%s", f, c.sandbox, saw)
			}
		})
	}
}

// At workspace-write a codex job may write its repository's git
// directory, so it can commit (#3586): Codex keeps .git read-only there,
// and a worktree's git directory is outside the job's directory.

func codexRepo(t *testing.T, dir string) {
	t.Helper()
	if _, err := exec.LookPath("git"); err != nil {
		t.Skip("no git")
	}
	for _, args := range [][]string{{"init", "-q"}, {"commit", "-q", "--allow-empty", "-m", "start"}} {
		cmd := exec.Command("git", append([]string{"-c", "user.name=t", "-c", "user.email=t@example.com"}, args...)...)
		cmd.Dir = dir
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v\n%s", args, err, out)
		}
	}
}

// writableRoots is the argument as codex gets it: a TOML (JSON) array, so a
// Windows path's backslashes come escaped.
func writableRoots(dir string) string {
	roots, _ := json.Marshal([]string{dir})
	return "arg=-c\narg=sandbox_workspace_write.writable_roots=" + string(roots) + "\n"
}

func TestACodexJobAtWorkspaceWriteMayWriteItsGitDirectory(t *testing.T) {
	for _, mode := range []string{"default", "acceptEdits"} {
		t.Run(mode, func(t *testing.T) {
			r := newRig(t, Config{Agent: "codex", Model: "o4", PermissionMode: mode})
			codexRepo(t, r.dir)
			f := r.runJob(fakeJob{id: 150, kind: "codex", card: 1, prompt: "Do it"})
			if f.exit != 0 {
				t.Fatalf("finish = %+v, want exit 0", f)
			}
			saw := r.agentSaw()
			want := "arg=--sandbox\narg=workspace-write\n" + "arg=-c\narg=approval_policy=\"never\"\n" + codexNetwork +
				"arg=-m\narg=o4\n" + writableRoots(filepath.Join(r.dir, ".git")) + "arg=Do it\n"
			if !strings.Contains(saw, want) {
				t.Fatalf("want codex run as\n%s\nit saw:\n%s", want, saw)
			}
		})
	}
}

// In a worktree the git directory given is the repository's common one,
// which holds the worktree's own (index, HEAD) as well as the objects and
// refs a commit writes, not the worktree.
func TestACodexJobInAWorktreeMayWriteTheRepositorysGitDirectory(t *testing.T) {
	r := newRig(t, Config{Agent: "codex", PermissionMode: "acceptEdits", Worktree: "on"})
	codexRepo(t, r.dir)
	out, err := exec.Command("git", "-C", r.dir, "rev-parse", "--show-toplevel").Output()
	if err != nil {
		t.Fatal(err)
	}
	top := filepath.Clean(strings.TrimSpace(string(out)))
	f := r.runJob(fakeJob{id: 151, kind: "codex", card: 58, prompt: "Do it"})
	saw := r.agentSaw()
	if !strings.Contains(f.body, "on branch card-58") {
		t.Fatalf("the job runs in a worktree; log: %s", f.body)
	}
	if !strings.Contains(saw, writableRoots(filepath.Join(top, ".git"))+"arg=Do it\n") {
		t.Fatalf("a worktree's codex job may write %s/.git:\n%s", top, saw)
	}
	if strings.Count(saw, "writable_roots") != 1 {
		t.Fatalf("one writable root, the common git directory:\n%s", saw)
	}
}

// Only workspace-write takes it: plan stays read-only, and
// bypassPermissions writes anywhere already. Outside a git repository
// there is nothing to commit to, and the log says so.
func TestACodexJobsGitDirectoryOnlyAtWorkspaceWriteInARepository(t *testing.T) {
	for _, mode := range []string{"plan", "bypassPermissions"} {
		r := newRig(t, Config{Agent: "codex", PermissionMode: mode})
		codexRepo(t, r.dir)
		r.runJob(fakeJob{id: 152, kind: "codex", card: 1, prompt: "Do it"})
		if saw := r.agentSaw(); strings.Contains(saw, "writable_roots") {
			t.Fatalf("%s: no writable roots:\n%s", mode, saw)
		}
	}

	r := newRig(t, Config{Agent: "codex", PermissionMode: "acceptEdits"})
	f := r.runJob(fakeJob{id: 153, kind: "codex", card: 1, prompt: "Do it"})
	if saw := r.agentSaw(); f.exit != 0 || strings.Contains(saw, "writable_roots") {
		t.Fatalf("outside a repository codex runs as it was: %+v\n%s", f, saw)
	}
	if !strings.Contains(f.body, "is not in a git repository, so the codex job can't commit there") {
		t.Fatalf("the log says why: %s", f.body)
	}

	// A claude job is not touched.
	r = newRig(t, Config{Agent: "claude", PermissionMode: "acceptEdits"})
	codexRepo(t, r.dir)
	r.runJob(fakeJob{id: 154, kind: "claude", card: 1, prompt: "Do it"})
	if saw := r.agentSaw(); strings.Contains(saw, "writable_roots") {
		t.Fatalf("claude takes no codex flags:\n%s", saw)
	}

	// Nor is a custom agent, even one whose own arguments say workspace-write.
	r = newRig(t, Config{Agent: "mine", PermissionMode: "acceptEdits"})
	r.w.Local.Agents["mine"] = self("agent", "--sandbox", "workspace-write")
	codexRepo(t, r.dir)
	r.runJob(fakeJob{id: 155, kind: "mine", card: 1, prompt: "Do it"})
	if saw := r.agentSaw(); !strings.Contains(saw, "arg=workspace-write\n") || strings.Contains(saw, "writable_roots") {
		t.Fatalf("a custom agent's command line is its own:\n%s", saw)
	}
}

func TestWorkspaceWriteReadsTheSandboxFlag(t *testing.T) {
	for argv, want := range map[string]bool{
		"exec --sandbox workspace-write x":    true,
		"exec --sandbox read-only x":          false,
		"exec --sandbox danger-full-access x": false,
		"exec workspace-write --sandbox":      false,
		"":                                    false,
	} {
		if got := workspaceWrite(strings.Fields(argv)); got != want {
			t.Errorf("workspaceWrite(%q) = %v, want %v", argv, got, want)
		}
	}
}

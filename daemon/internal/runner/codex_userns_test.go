package runner

import (
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"testing"
)

// Before a codex job in Codex's own sandbox on Linux, the daemon checks
// that the job may make an unprivileged user namespace, which the
// sandbox (bubblewrap) needs, and refuses the job when it can't (#4447).

func init() {
	// userns <exit> <marker> <output>: the namespace check, standing in
	// for unshare -Ur true. It touches marker, prints output and exits.
	helpers["userns"] = func(args []string) int {
		_ = os.WriteFile(args[1], nil, 0o600)
		os.Stdout.WriteString(args[2])
		rc, _ := strconv.Atoi(args[0])
		return rc
	}
}

const usernsRefused = "unshare: write failed /proc/self/uid_map: Operation not permitted"

// usernsRig is a codex rig on "linux" whose namespace check exits rc.
func usernsRig(t *testing.T, mode, goos string, rc int) (*rig, string) {
	t.Helper()
	r := newRig(t, Config{Agent: "codex", PermissionMode: mode})
	r.w.GOOS = goos
	marker := filepath.Join(t.TempDir(), "checked")
	path, _ := filepath.Abs(os.Args[0])
	r.w.usernsCheck = []string{path, "helper", "userns", strconv.Itoa(rc), marker, usernsRefused}
	return r, marker
}

func checked(marker string) bool {
	_, err := os.Stat(marker)
	return err == nil
}

func TestACodexJobIsRefusedWhereUserNamespacesAre(t *testing.T) {
	for _, mode := range []string{"plan", "default", "acceptEdits"} {
		t.Run(mode, func(t *testing.T) {
			r, marker := usernsRig(t, mode, "linux", 1)
			f := r.runJob(fakeJob{id: 160, kind: "codex", card: 1, prompt: "Do it"})
			if saw := r.agentSaw(); saw != "" {
				t.Fatalf("codex ran:\n%s", saw)
			}
			if !checked(marker) {
				t.Fatal("the namespace check didn't run")
			}
			if f.exit != 1 || f.status != "failed" {
				t.Fatalf("finish = %+v; want failed", f)
			}
			for _, want := range []string{
				"needs unprivileged user namespaces", usernsRefused, "permission mode " + mode,
				"AppArmor profile", "kernel.apparmor_restrict_unprivileged_userns=0", "bypassPermissions",
			} {
				if !strings.Contains(f.body, want) {
					t.Errorf("the log doesn't say %q:\n%s", want, f.body)
				}
			}
		})
	}
}

func TestACodexJobRunsWhereUserNamespacesAreAllowed(t *testing.T) {
	r, marker := usernsRig(t, "acceptEdits", "linux", 0)
	f := r.runJob(fakeJob{id: 161, kind: "codex", card: 1, prompt: "Do it"})
	if !checked(marker) {
		t.Fatal("the namespace check didn't run")
	}
	if f.exit != 0 || !strings.Contains(r.agentSaw(), "arg=--sandbox\narg=workspace-write\n") {
		t.Fatalf("finish = %+v; want codex run, it saw:\n%s", f, r.agentSaw())
	}
}

// No sandbox, not Linux, or not codex: nothing to check.
func TestTheNamespaceCheckIsOnlyForCodexsLinuxSandbox(t *testing.T) {
	for _, c := range []struct{ name, agent, mode, goos string }{
		{"bypassPermissions", "codex", "bypassPermissions", "linux"},
		{"macOS", "codex", "acceptEdits", "darwin"},
		{"claude", "claude", "acceptEdits", "linux"},
	} {
		t.Run(c.name, func(t *testing.T) {
			r, marker := usernsRig(t, c.mode, c.goos, 1)
			r.w.Runner.Config.Agent = c.agent
			f := r.runJob(fakeJob{id: 162, kind: c.agent, card: 1, prompt: "Do it"})
			if checked(marker) {
				t.Fatal("the namespace check ran")
			}
			if f.exit != 0 || r.agentSaw() == "" {
				t.Fatalf("finish = %+v; want the agent run", f)
			}
		})
	}
}

// A check that can't run (no unshare) says so, and the job runs as it
// did before there was one.
func TestACodexJobRunsWhenTheNamespaceCheckCantRun(t *testing.T) {
	for _, c := range []struct {
		name  string
		check []string
	}{
		{"missing", []string{filepath.Join(t.TempDir(), "no-unshare")}},
		{"exit 127", nil},
	} {
		t.Run(c.name, func(t *testing.T) {
			r, _ := usernsRig(t, "plan", "linux", 127)
			if c.check != nil {
				r.w.usernsCheck = c.check
			}
			f := r.runJob(fakeJob{id: 163, kind: "codex", card: 1, prompt: "Do it"})
			if f.exit != 0 || r.agentSaw() == "" {
				t.Fatalf("finish = %+v; want codex run", f)
			}
			if !strings.Contains(f.body, "couldn't check that codex's sandbox can make a user namespace") {
				t.Fatalf("the log doesn't say the check couldn't run:\n%s", f.body)
			}
		})
	}
}

// On a Linux machine, the real check (unshare -Ur true) gives what the
// machine gives.
func TestTheRealNamespaceCheckOnLinux(t *testing.T) {
	if runtime.GOOS != "linux" {
		t.Skip("Linux only")
	}
	if _, err := exec.LookPath("unshare"); err != nil {
		t.Skip("no unshare here")
	}
	allowed := exec.Command("unshare", "-Ur", "true").Run() == nil
	r := newRig(t, Config{Agent: "codex", PermissionMode: "plan"})
	r.w.GOOS = "linux"
	r.w.usernsCheck = nil
	f := r.runJob(fakeJob{id: 164, kind: "codex", card: 1, prompt: "Do it"})
	if ran := r.agentSaw() != ""; ran != allowed {
		t.Fatalf("namespaces allowed = %v, but codex ran = %v: %+v", allowed, ran, f)
	}
}

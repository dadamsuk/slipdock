package runner

import (
	"os"
	"path/filepath"
	"runtime"
	"testing"

	"github.com/dadamsuk/slipdock/daemon/internal/executor"
)

// What a test needs of the machine it runs on, or a skip that says why:
// root, a sandbox or a container can take away what a test relies on
// (#4311).

// permissionsHold skips a test that relies on a directory's mode to stop
// the daemon writing in it, where it doesn't: root, or an account holding
// CAP_DAC_OVERRIDE (as some sandboxes give one that isn't root), writes
// past it. It tries rather than asking for the euid, which a capability
// gets past.
func permissionsHold(t *testing.T) {
	t.Helper()
	if runtime.GOOS == "windows" {
		t.Skip("folder permissions differ on Windows")
	}
	dir := filepath.Join(t.TempDir(), "read-only")
	if err := os.Mkdir(dir, 0o500); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.Chmod(dir, 0o700) })
	if err := os.WriteFile(filepath.Join(dir, "x"), []byte("x"), 0o600); err == nil {
		t.Skip("this account writes past a directory's permissions (root, or CAP_DAC_OVERRIDE), so none can be refused here")
	}
}

// confinedOrSkip skips a test that runs jobs under confined where
// confined can't run one, or fails it on CI's executor jobs
// (SLIPDOCK_EXECUTOR_TESTS=1), where it must. Ready reads only what the
// kernel offers, so it also runs a command confined: a sandbox's seccomp
// filter can refuse landlock_restrict_self on a kernel that offers it.
func confinedOrSkip(t *testing.T, s executor.Settings) {
	t.Helper()
	if runtime.GOOS != "linux" && runtime.GOOS != "darwin" {
		t.Skip("confined is Linux and macOS only")
	}
	s.GOOS, s.Launcher = runtime.GOOS, os.Args[0]
	skip := func(format string, args ...any) {
		t.Helper()
		if os.Getenv("SLIPDOCK_EXECUTOR_TESTS") == "1" {
			t.Fatalf("SLIPDOCK_EXECUTOR_TESTS=1, but "+format, args...)
		}
		t.Skipf(format, args...)
	}
	ex, err := executor.New(executor.Confined, s)
	if err != nil {
		t.Fatal(err)
	}
	if err := ex.Ready(); err != nil {
		skip("%v", err)
	}
	cmd, err := ex.Command(executor.Proc{Dir: t.TempDir()}, "/bin/sh", "-c", "exit 0")
	if err != nil {
		skip("%v", err)
	}
	if out, err := cmd.CombinedOutput(); err != nil {
		skip("confined says it is ready, but can't run a command here: %v %s", err, out)
	}
}

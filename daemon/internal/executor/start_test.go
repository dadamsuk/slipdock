package executor

import (
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
)

// Every command an executor makes is started through Start (#3590): on
// Windows it is made suspended, and only Start lets it run, so a bare
// cmd.Start() there would leave the job hanging, never running. The
// daemon's own code in the packages that start executors' commands may
// call .Start() only in Start itself.
func TestExecutorsCommandsStartOnlyThroughStart(t *testing.T) {
	bare := regexp.MustCompile(`\.Start\(\)`)
	for _, dir := range []string{".", "../runner"} {
		files, err := filepath.Glob(filepath.Join(dir, "*.go"))
		if err != nil || len(files) == 0 {
			t.Fatalf("no Go files in %s: %v", dir, err)
		}
		for _, f := range files {
			if strings.HasSuffix(f, "_test.go") || filepath.Base(f) == "start.go" && dir == "." {
				continue
			}
			src, err := os.ReadFile(f)
			if err != nil {
				t.Fatal(err)
			}
			for i, line := range strings.Split(string(src), "\n") {
				if bare.MatchString(line) {
					t.Errorf("%s:%d: %s\n  start an executor's command with executor.Start(cmd), not cmd.Start()",
						f, i+1, strings.TrimSpace(line))
				}
			}
		}
	}
}

// Start reports a command that can't start, and runs one that can.
func TestStartStartsTheCommandOrSaysWhy(t *testing.T) {
	ex, err := New(Me, Settings{})
	if err != nil {
		t.Fatal(err)
	}
	cmd, _ := ex.Command(Proc{Dir: t.TempDir()}, filepath.Join(t.TempDir(), "no-such-program"))
	if err := Start(cmd); err == nil {
		t.Error("a program that isn't there started")
	}
	cmd, _ = ex.Command(Proc{Dir: t.TempDir()}, os.Args[0], "helper-exit")
	if err := Start(cmd); err != nil {
		t.Fatal(err)
	}
	if err := cmd.Wait(); err != nil {
		t.Errorf("the command didn't run to its end: %v", err)
	}
}

func init() { helpers["helper-exit"] = func([]string) int { return 0 } }

//go:build windows

package executor

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"testing"
	"time"
)

func init() {
	helpers["helper-tick"] = helperTickWin
	helpers["helper-orphan"] = helperOrphan
}

// helperTickWin writes a count into args[0] every 20ms, for an hour at
// most: a process that is running ticks.
func helperTickWin(args []string) int {
	_ = os.WriteFile(args[0]+".pid", []byte(strconv.Itoa(os.Getpid())), 0o600)
	for i := 0; i < 180000; i++ {
		_ = os.WriteFile(args[0], []byte(strconv.Itoa(i)), 0o600)
		time.Sleep(20 * time.Millisecond)
	}
	return 0
}

// helperOrphan is a job that starts a child ticking in args[0] and exits
// at once, so the child outlives its parent: taskkill /T can't reach it.
func helperOrphan(args []string) int {
	c := exec.Command(os.Args[0], "helper-tick", args[0])
	if err := c.Start(); err != nil {
		fmt.Println(err)
		return 1
	}
	return 0
}

func ticksWithin(path string, d time.Duration) bool {
	before, _ := os.ReadFile(path)
	for end := time.Now().Add(d); time.Now().Before(end); {
		time.Sleep(50 * time.Millisecond)
		if after, _ := os.ReadFile(path); len(after) > 0 && string(after) != string(before) {
			return true
		}
	}
	return false
}

// killTicker kills the process ticking in path, if it is there.
func killTicker(path string) {
	if data, err := os.ReadFile(path + ".pid"); err == nil {
		if pid, err := strconv.Atoi(string(data)); err == nil && pid > 0 {
			if p, err := os.FindProcess(pid); err == nil {
				_ = p.Kill()
			}
		}
	}
}

func waitFor(t *testing.T, cond func() bool) {
	t.Helper()
	for end := time.Now().Add(10 * time.Second); time.Now().Before(end); time.Sleep(50 * time.Millisecond) {
		if cond() {
			return
		}
	}
	t.Fatal("timed out")
}

// Cancelling a job stops a process whose parent has already exited
// (#3590): the job object holds it, where taskkill /T, following parent
// links, missed it. Another job's process is left alone.
func TestStoppingAJobStopsAnOrphanOnWindows(t *testing.T) {
	dir := t.TempDir()
	orphan, neighbour := filepath.Join(dir, "orphan"), filepath.Join(dir, "neighbour")
	t.Cleanup(func() { killTicker(orphan); killTicker(neighbour) })
	ex, err := New(Me, Settings{GOOS: runtime.GOOS})
	if err != nil {
		t.Fatal(err)
	}

	nb, _ := ex.Command(Proc{Dir: dir}, os.Args[0], "helper-tick", neighbour)
	if err := Start(nb); err != nil {
		t.Fatal(err)
	}
	go func() { _ = nb.Wait() }()
	t.Cleanup(func() { ex.Stop(nb, true) })

	cmd, _ := ex.Command(Proc{Dir: dir}, os.Args[0], "helper-orphan", orphan)
	if err := Start(cmd); err != nil {
		t.Fatal(err)
	}
	// The job's own process exits as soon as its child has started.
	done := make(chan error, 1)
	go func() { done <- cmd.Wait() }()
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("the job failed: %v", err)
		}
	case <-time.After(30 * time.Second):
		t.Fatal("the job didn't exit")
	}
	waitFor(t, func() bool {
		_, e1 := os.Stat(orphan)
		_, e2 := os.Stat(neighbour)
		return e1 == nil && e2 == nil
	})
	if !ticksWithin(orphan, 10*time.Second) || !ticksWithin(neighbour, 10*time.Second) {
		t.Fatal("the processes aren't ticking: the test proves nothing")
	}

	ex.Stop(cmd, false)
	ex.Stop(cmd, true)

	if ticksWithin(orphan, time.Second) {
		t.Error("a child whose parent had exited outlived the stop")
	}
	if !ticksWithin(neighbour, 10*time.Second) {
		t.Error("another job's process was stopped")
	}
	if _, ok := jobOf(cmd); ok {
		t.Error("the forced stop left the job object open")
	}
}

// A command an executor makes is suspended until Start lets it run, in a
// job object of its own.
func TestStartPutsTheJobInAJobObject(t *testing.T) {
	ex, _ := New(Me, Settings{GOOS: runtime.GOOS})
	tick := filepath.Join(t.TempDir(), "tick")
	t.Cleanup(func() { killTicker(tick) })
	cmd, _ := ex.Command(Proc{Dir: t.TempDir()}, os.Args[0], "helper-tick", tick)
	if err := Start(cmd); err != nil {
		t.Fatal(err)
	}
	go func() { _ = cmd.Wait() }()
	t.Cleanup(func() { ex.Stop(cmd, true) })
	if _, ok := jobOf(cmd); !ok {
		t.Fatal("the job has no job object")
	}
	waitFor(t, func() bool { return ticksWithin(tick, time.Second) })
}

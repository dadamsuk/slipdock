//go:build windows

package executor

import (
	"fmt"
	"os/exec"
	"runtime"
	"strconv"
	"sync"
	"syscall"
	"unsafe"
	"weak"
)

// A job's processes on Windows are held in a job object of its own
// (#3590): taskkill /T follows parent links, so a process whose parent
// had exited escaped it, where a job object holds every process started
// inside it whatever became of its parent. The command starts suspended
// (inGroup), Start puts it in a fresh job object and only then resumes
// it, so nothing it starts can be outside the object; stopping the job
// terminates the object. Not kill-on-close: as on Linux and macOS, what a
// job leaves running after a normal exit, or when the daemon dies, is left.

const (
	createSuspended  = 0x00000004
	thSnapThread     = 0x00000004
	threadSuspendRes = 0x0002
	processSetQuota  = 0x0100
	processTerminate = 0x0001
	stoppedExitCode  = 1
	resumeFailed     = 0xFFFFFFFF // ResumeThread's (DWORD)-1
)

var (
	kernel32               = syscall.NewLazyDLL("kernel32.dll")
	procCreateJobObjectW   = kernel32.NewProc("CreateJobObjectW")
	procAssignProcessToJob = kernel32.NewProc("AssignProcessToJobObject")
	procTerminateJobObject = kernel32.NewProc("TerminateJobObject")
	procThread32First      = kernel32.NewProc("Thread32First")
	procThread32Next       = kernel32.NewProc("Thread32Next")
	procOpenThread         = kernel32.NewProc("OpenThread")
	procResumeThread       = kernel32.NewProc("ResumeThread")
	jobsMu                 sync.Mutex
	jobs                   = map[weak.Pointer[exec.Cmd]]syscall.Handle{}
)

// threadEntry32 is THREADENTRY32.
type threadEntry32 struct {
	size, usage, threadID, ownerPID uint32
	basePri, deltaPri               int32
	flags                           uint32
}

// inGroup starts cmd in a process group of its own, apart from the
// daemon's console, and suspended: Start puts it in its job object, then
// lets it run.
func inGroup(cmd *exec.Cmd) {
	cmd.SysProcAttr = &syscall.SysProcAttr{CreationFlags: syscall.CREATE_NEW_PROCESS_GROUP | createSuspended}
}

// adopt puts a started cmd in a job object of its own and resumes it. A
// job object that can't be made or joined leaves the job to taskkill /T,
// as before; a job that can't be resumed is killed, since it would never
// run.
func adopt(cmd *exec.Cmd) error {
	if cmd.SysProcAttr == nil || cmd.SysProcAttr.CreationFlags&createSuspended == 0 {
		return nil
	}
	pid := cmd.Process.Pid
	if job, err := newJobFor(pid); err == nil {
		key := weak.Make(cmd)
		jobsMu.Lock()
		jobs[key] = job
		jobsMu.Unlock()
		runtime.AddCleanup(cmd, release, key)
	}
	if err := resume(pid); err != nil {
		_ = cmd.Process.Kill()
		_ = cmd.Wait()
		return fmt.Errorf("the job didn't start: resuming it: %w", err)
	}
	return nil
}

// newJobFor makes a job object and puts process pid in it.
func newJobFor(pid int) (syscall.Handle, error) {
	r, _, err := procCreateJobObjectW.Call(0, 0)
	if r == 0 {
		return 0, err
	}
	job := syscall.Handle(r)
	proc, err := syscall.OpenProcess(processSetQuota|processTerminate, false, uint32(pid))
	if err != nil {
		_ = syscall.CloseHandle(job)
		return 0, err
	}
	defer syscall.CloseHandle(proc)
	if r, _, err := procAssignProcessToJob.Call(uintptr(job), uintptr(proc)); r == 0 {
		_ = syscall.CloseHandle(job)
		return 0, err
	}
	return job, nil
}

// resume lets every thread of the suspended process pid run: a process
// just made has one.
func resume(pid int) error {
	snap, err := syscall.CreateToolhelp32Snapshot(thSnapThread, 0)
	if err != nil {
		return err
	}
	defer syscall.CloseHandle(snap)
	te := threadEntry32{size: uint32(unsafe.Sizeof(threadEntry32{}))}
	resumed := 0
	r, _, _ := procThread32First.Call(uintptr(snap), uintptr(unsafe.Pointer(&te)))
	for r != 0 {
		if te.ownerPID == uint32(pid) {
			t, _, oerr := procOpenThread.Call(threadSuspendRes, 0, uintptr(te.threadID))
			if t == 0 {
				return oerr
			}
			n, _, rerr := procResumeThread.Call(t)
			_ = syscall.CloseHandle(syscall.Handle(t))
			if uint32(n) == resumeFailed {
				return rerr
			}
			resumed++
		}
		te.size = uint32(unsafe.Sizeof(threadEntry32{}))
		r, _, _ = procThread32Next.Call(uintptr(snap), uintptr(unsafe.Pointer(&te)))
	}
	if resumed == 0 {
		return fmt.Errorf("no thread of process %d found", pid)
	}
	return nil
}

// jobOf is cmd's job object, if it has one.
func jobOf(cmd *exec.Cmd) (syscall.Handle, bool) {
	jobsMu.Lock()
	defer jobsMu.Unlock()
	h, ok := jobs[weak.Make(cmd)]
	return h, ok
}

// release closes the job object under key, if it is still open.
func release(key weak.Pointer[exec.Cmd]) {
	jobsMu.Lock()
	h, ok := jobs[key]
	delete(jobs, key)
	jobsMu.Unlock()
	if ok {
		_ = syscall.CloseHandle(h)
	}
}

// signalTree stops the job and every process it started. With a job
// object, terminating it stops every process in it, a child whose parent
// has gone included; without one, taskkill /T walks the tree from the
// job's process. Windows has no polite signal for a console program in
// another group, so both asks are the same. Forced, the object is closed.
func signalTree(cmd *exec.Cmd, force bool) {
	if cmd.Process == nil {
		return
	}
	if job, ok := jobOf(cmd); ok {
		_, _, _ = procTerminateJobObject.Call(uintptr(job), stoppedExitCode)
		if force {
			release(weak.Make(cmd))
		}
	} else {
		kill := exec.Command("taskkill", "/T", "/F", "/PID", strconv.Itoa(cmd.Process.Pid))
		_ = kill.Run()
	}
	if force {
		_ = cmd.Process.Kill()
	}
}

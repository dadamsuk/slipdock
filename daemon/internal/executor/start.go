package executor

import "os/exec"

// Start starts a command an executor made, and is the only way to: on
// Windows the command is made suspended, and Start puts it in its job
// object before letting it run (see proc_windows.go), so a command started
// any other way there would never run. Elsewhere it is cmd.Start.
func Start(cmd *exec.Cmd) error {
	if err := cmd.Start(); err != nil {
		return err
	}
	return adopt(cmd)
}

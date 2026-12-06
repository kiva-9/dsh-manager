//go:build windows

package official

import (
	"os/exec"
	"syscall"
)

func hideWindow(cmd *exec.Cmd) {
	// A plain console app can leave a flashing console when started from a
	// Windows GUI process. This child communicates solely through pipes.
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: 0x08000000}
}

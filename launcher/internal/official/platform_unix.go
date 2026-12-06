//go:build !windows

package official

import "os/exec"

func hideWindow(*exec.Cmd) {}

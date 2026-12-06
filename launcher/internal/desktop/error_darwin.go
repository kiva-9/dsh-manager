//go:build darwin

package desktop

import (
	"os/exec"
	"strings"
)

func ShowStartupError(message string) {
	const script = `on run argv
		display dialog (item 1 of argv) with title "DSH Manager" buttons {"好"} default button 1 with icon caution
	end run`
	_ = exec.Command("/usr/bin/osascript", "-e", script, "--", strings.ReplaceAll(message, "\x00", "�")).Run()
}

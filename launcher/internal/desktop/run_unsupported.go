//go:build !windows && (!darwin || !cgo)

package desktop

import (
	"errors"

	"github.com/kiva-9/dsh-manager/launcher/internal/diagnostics"
	"github.com/kiva-9/dsh-manager/launcher/internal/launch"
)

func Run(*launch.Controller, string, *diagnostics.Logs) error {
	return errors.New("桌面窗口支持 Windows 或启用 CGO 的 macOS")
}

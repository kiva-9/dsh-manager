//go:build windows

package desktop

import (
	"strings"
	"unsafe"

	"golang.org/x/sys/windows"
)

func ShowStartupError(message string) {
	text, _ := windows.UTF16PtrFromString(strings.ReplaceAll(message, "\x00", "�"))
	title, _ := windows.UTF16PtrFromString("DSH Manager")
	windows.NewLazySystemDLL("user32.dll").NewProc("MessageBoxW").Call(0,
		uintptr(unsafe.Pointer(text)), uintptr(unsafe.Pointer(title)), 0x00010010)
}

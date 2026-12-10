//go:build windows || (darwin && cgo)

package desktop

import (
	"embed"
	"io/fs"
	"log"
	"os"
	"path/filepath"
	"runtime"
	"sync/atomic"
	"time"

	"github.com/kiva-9/dsh-manager/launcher/internal/appupdate"
	"github.com/kiva-9/dsh-manager/launcher/internal/diagnostics"
	"github.com/kiva-9/dsh-manager/launcher/internal/launch"
	"github.com/wailsapp/wails/v3/pkg/application"
	"github.com/wailsapp/wails/v3/pkg/events"
)

//go:embed frontend/*
var assets embed.FS

const appName = "DSH Manager"

// NSWindowCollectionBehaviorCanJoinAllApplications (macOS 13+) keeps the
// window out of Stage Manager's app layout, like a menu-bar utility panel.
// Wails v3.1 does not expose this AppKit constant yet.
const macCanJoinAllApplications application.MacWindowCollectionBehavior = 1 << 18

func Run(c *launch.Controller, stateDir string, logs *diagnostics.Logs) error {
	files, err := fs.Sub(assets, "frontend")
	if err != nil {
		return err
	}
	webview := filepath.Join(stateDir, "webview")
	if err := os.MkdirAll(webview, 0o700); err != nil {
		return err
	}
	bridge := &Bridge{controller: c, logs: logs}
	var allowQuit, quitPrompt atomic.Bool
	var requestQuit func()
	var manager *appupdate.Manager
	app := application.New(application.Options{
		Name: appName, Description: "官方 DSH Web 的桌面启动器", Icon: mark(false),
		Services: []application.Service{application.NewService(bridge)},
		Assets:   application.AssetOptions{Handler: application.BundledAssetFileServer(files)},
		// macOS runs as a menu-bar app: no Dock icon. The main window is still
		// shown and focused on launch by the handler below.
		Mac:     application.MacOptions{ActivationPolicy: application.ActivationPolicyAccessory},
		Windows: application.WindowsOptions{DisableQuitOnLastWindowClosed: true, WebviewUserDataPath: webview},
		ShouldQuit: func() bool {
			if allowQuit.Load() {
				return true
			}
			snapshot := bridge.Snapshot()
			if !snapshot.Running && !snapshot.Busy {
				return true
			}
			// Leave the native event loop free; the explicit quit path stops
			// DSH only after the user approves and waits for ownership to clear.
			go requestQuit()
			return false
		},
		OnShutdown: func() {
			if manager != nil {
				manager.Close()
			}
			if c.Snapshot().Running {
				if err := c.Stop(); err != nil {
					log.Printf("DSH shutdown: %v", err)
				}
			}
		},
	})
	manager = appupdate.New(app.Updater)
	bridge.manager = manager
	bridge.allowUpdateExit = allowQuit.Store
	bridge.openReleases = func() error { return app.Browser.OpenURL(appupdate.ReleasesURL) }
	main := app.Window.NewWithOptions(application.WebviewWindowOptions{
		Name: "manager", Title: appName, URL: "/index.html", Width: 860, Height: 724,
		MinWidth: 650, MinHeight: 500, InitialPosition: application.WindowCentered, DefaultContextMenuDisabled: true,
		Mac: application.MacWindow{
			WindowClass: application.MacWindowClassPanel,
			PanelPreferences: application.MacPanelPreferences{
				UtilityWindow: true,
				NonActivating: true,
			},
			CollectionBehavior: macCanJoinAllApplications,
		},
	})
	popover := app.Window.NewWithOptions(application.WebviewWindowOptions{
		Name: "summary", Title: "DSH 速览", URL: "/tray.html", Width: 368, Height: 376,
		Frameless: true, AlwaysOnTop: true, Hidden: true, DisableResize: true, HideOnFocusLost: true, DefaultContextMenuDisabled: true,
		Windows: application.WindowsWindow{HiddenOnTaskbar: true},
	})
	for _, win := range []*application.WebviewWindow{main, popover} {
		win.RegisterHook(events.Common.WindowClosing, func(e *application.WindowEvent) {
			if !allowQuit.Load() {
				e.Cancel()
				win.Hide()
			}
		})
	}
	tray := app.SystemTray.New()
	tray.SetTooltip(appName + " · 点击查看 DSH 状态")
	if runtime.GOOS == "darwin" {
		tray.SetTemplateIcon(mark(true))
	} else {
		tray.SetIcon(mark(false))
	}
	// Wails positions this window against the actual icon/monitor and handles
	// the click/blur race on Windows. Left-click is a popover, not a menu.
	tray.AttachWindow(popover).WindowOffset(8)
	bridge.showMain = func() {
		popover.Hide()
		main.Show()
		if main.IsMinimised() {
			main.UnMinimise()
		}
		main.Focus()
	}
	bridge.hideTray = func() { popover.Hide() }
	bridge.copyText = app.Clipboard.SetText
	bridge.quit = func() {
		allowQuit.Store(true)
		// Allow the binding reply to be delivered before destroying WebViews.
		time.AfterFunc(60*time.Millisecond, app.Quit)
	}
	requestQuit = func() {
		if !quitPrompt.CompareAndSwap(false, true) {
			return
		}
		state := bridge.Snapshot()
		finish := func() {
			defer quitPrompt.Store(false)
			if err := bridge.Dispatch("quit", "", state.Active); err != nil {
				app.Dialog.Error().SetTitle("未退出 DSH Manager").SetMessage(err.Error()).Show()
			}
		}
		if !state.Running || state.Busy {
			finish()
			return
		}
		bridge.showMain()
		dialog := app.Dialog.Warning().SetTitle("停止 DSH 并退出？").SetMessage("退出会停止此启动器管理的 DSH Web。请先在网页中保存工作。")
		dialog.AddButton("取消").SetAsDefault().SetAsCancel().OnClick(func() { quitPrompt.Store(false) })
		dialog.AddButton("停止并退出").OnClick(func() { go finish() })
		dialog.Show()
	}
	menu := app.NewMenu()
	menu.Add("打开管理窗口").OnClick(func(*application.Context) { bridge.showMain() })
	menu.Add("打开托盘速览").OnClick(func(*application.Context) { tray.ShowWindow() })
	menu.AddSeparator()
	menu.Add("退出 DSH Manager…").OnClick(func(*application.Context) { go requestQuit() })
	tray.SetMenu(menu)
	tray.OnRightClick(tray.OpenMenu)
	if runtime.GOOS == "darwin" {
		app.Event.OnApplicationEvent(events.Mac.ApplicationShouldHandleReopen, func(*application.ApplicationEvent) { bridge.showMain() })
		// Accessory apps are not activated by Wails at launch; bring the main
		// window forward explicitly so the first run behaves like a normal app.
		app.Event.OnApplicationEvent(events.Mac.ApplicationDidFinishLaunching, func(*application.ApplicationEvent) {
			bridge.showMain()
		})
	}
	return app.Run()
}

package main

import (
	"errors"
	"flag"
	"fmt"
	"os"
	"path/filepath"

	"github.com/gofrs/flock"
	"github.com/kiva-9/dsh-manager/launcher/internal/desktop"
	"github.com/kiva-9/dsh-manager/launcher/internal/diagnostics"
	"github.com/kiva-9/dsh-manager/launcher/internal/launch"
	"github.com/kiva-9/dsh-manager/launcher/internal/official"
	"github.com/wailsapp/wails/v3/pkg/updater"
)

func main() {
	// The Wails replacement helper starts while the old application still
	// owns the manager lock. Handle helper mode before acquiring that lock.
	updater.HandleHelperMode()
	workspace := flag.String("workspace", "", "DSH Web initial working directory; defaults to the user's home")
	flag.Parse()
	if err := run(*workspace); err != nil {
		fmt.Fprintln(os.Stderr, err)
		desktop.ShowStartupError(err.Error())
		os.Exit(1)
	}
}

func run(workspace string) error {
	if workspace == "" {
		home, err := os.UserHomeDir()
		if err != nil {
			return errors.New("无法确定当前用户的主目录")
		}
		workspace = home
	}
	workspace, err := filepath.Abs(workspace)
	if err != nil {
		return fmt.Errorf("无法解析工作区路径：%w", err)
	}
	if info, err := os.Stat(workspace); err != nil || !info.IsDir() {
		return errors.New("指定的工作区目录不存在")
	}
	config, err := os.UserConfigDir()
	if err != nil {
		return errors.New("无法确定启动器的用户设置目录")
	}
	directory := filepath.Join(config, "DSH Manager Launcher")
	if err := os.MkdirAll(directory, 0o700); err != nil {
		return fmt.Errorf("无法创建启动器设置目录：%w", err)
	}
	lock := flock.New(filepath.Join(directory, "manager.lock"))
	ok, err := lock.TryLock()
	if err != nil {
		return fmt.Errorf("无法锁定启动器的版本记录：%w", err)
	}
	if !ok {
		return errors.New("启动器已经运行，请从菜单栏或系统托盘打开")
	}
	defer lock.Close()
	logs := diagnostics.New(filepath.Join(directory, "logs"))
	logs.Manager.Append("INFO", "DSH Manager 已启动")
	store := launch.FileStore{Directory: directory}
	selected, err := store.Load()
	if err != nil {
		logs.Manager.Append("ERROR", err.Error())
		return err
	}
	runtime := official.Runtime{StateDir: directory, Workspace: workspace, OpenURL: openBrowser, Log: logs.DSH}
	controller := launch.New(runtime, store, selected, logs.Manager)
	if err := desktop.Run(controller, directory, logs); err != nil {
		logs.Manager.Append("ERROR", err.Error())
		return err
	}
	logs.Manager.Append("INFO", "DSH Manager 已退出")
	return nil
}

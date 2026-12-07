package desktop

import (
	"errors"

	"github.com/kiva-9/dsh-manager/launcher/internal/appupdate"
	"github.com/kiva-9/dsh-manager/launcher/internal/launch"
)

func (b *Bridge) ManagerStatus() appupdate.Status {
	if b.manager == nil {
		return appupdate.Status{Version: appupdate.BuildVersion, Channel: "dev", Phase: "disabled", Message: "启动器更新尚未初始化。"}
	}
	return b.manager.Status()
}

func (b *Bridge) ManagerAction(action, target, expectedActive string) (result error) {
	if action == "releases" {
		if b.openReleases == nil {
			return errors.New("无法打开系统浏览器")
		}
		return b.openReleases()
	}
	if b.manager == nil {
		return errors.New("启动器更新尚未初始化")
	}
	if !b.operation.TryLock() {
		return launch.ErrBusy
	}
	defer b.operation.Unlock()
	if b.closing {
		return errors.New("启动器正在退出")
	}
	state := b.controller.Snapshot()
	if state.Busy {
		return launch.ErrBusy
	}
	b.logManagerAction(action, target)
	defer func() {
		if b.logs == nil {
			return
		}
		if result != nil {
			b.logs.Manager.Append("ERROR", result.Error())
		} else {
			b.logs.Manager.Append("INFO", b.manager.Status().Message)
		}
	}()
	switch action {
	case "check":
		return b.manager.Check()
	case "download":
		return b.manager.Download(target)
	case "restart":
		if state.Active != expectedActive {
			return errors.New("DSH 运行状态已变化，请确认最新状态后重试")
		}
		allowExit := false
		err := b.manager.Restart(target, func() error {
			current := b.controller.Snapshot()
			if current.Busy || current.Active != expectedActive {
				return errors.New("DSH 运行状态已变化，未安装启动器更新")
			}
			if current.Running {
				if err := b.controller.Stop(); err != nil {
					return err
				}
			}
			b.closing = true
			allowExit = true
			if b.allowUpdateExit != nil {
				b.allowUpdateExit(true)
			}
			return nil
		})
		if err != nil && allowExit {
			b.closing = false
			if b.allowUpdateExit != nil {
				b.allowUpdateExit(false)
			}
		}
		return err
	default:
		return errors.New("未知的启动器更新操作")
	}
}

func (b *Bridge) logManagerAction(action, target string) {
	if b.logs == nil {
		return
	}
	switch action {
	case "check":
		b.logs.Manager.Append("INFO", "正在检查启动器更新")
	case "download":
		b.logs.Manager.Append("INFO", "正在下载启动器 "+target)
	case "restart":
		b.logs.Manager.Append("INFO", "正在准备安装启动器 "+target)
	}
}

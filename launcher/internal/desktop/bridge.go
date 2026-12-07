package desktop

import (
	"errors"
	"slices"
	"strconv"
	"sync"

	"github.com/kiva-9/dsh-manager/launcher/internal/appupdate"
	"github.com/kiva-9/dsh-manager/launcher/internal/diagnostics"
	"github.com/kiva-9/dsh-manager/launcher/internal/launch"
)

type controller interface {
	Snapshot() launch.Snapshot
	Primary() error
	Restart() error
	RetrySave(string) error
	Stop() error
	Check() error
	Apply() error
	SetChannel(string) error
	SetHistoryLimit(int) error
	Rollback(string) error
}

// Bridge is shared by the two embedded views. Window-only actions remain
// available during a package operation; service operations never queue.
type Bridge struct {
	controller               controller
	operation                sync.Mutex
	closing                  bool
	showMain, hideTray, quit func()
	copyText                 func(string) bool
	logs                     *diagnostics.Logs
	manager                  managerUpdater
	openReleases             func() error
	allowUpdateExit          func(bool)
}

type managerUpdater interface {
	Status() appupdate.Status
	Check() error
	Download(string) error
	Restart(string, func() error) error
}

func (b *Bridge) Snapshot() launch.Snapshot {
	s := b.controller.Snapshot()
	if !s.Busy && b.manager != nil {
		if update := b.manager.Status(); update.Busy {
			s.Busy, s.Activity = true, update.Message
		}
	}
	return s
}

// Dispatch checks the view's displayed target after confirmation. A channel
// change or an operation in the other window must not retarget a click.
func (b *Bridge) Dispatch(action, target, expectedActive string) error {
	switch action {
	case "showMain":
		b.showMain()
		return nil
	case "hideTray":
		b.hideTray()
		return nil
	case "copyAddress":
		if !b.copyText(launch.Address) {
			return errors.New("无法复制地址，请手动选择或输入")
		}
		return nil
	}
	if !b.operation.TryLock() {
		return launch.ErrBusy
	}
	defer b.operation.Unlock()
	if b.closing {
		return errors.New("启动器正在退出")
	}
	s := b.controller.Snapshot()
	if s.Busy {
		return launch.ErrBusy
	}
	changed := errors.New("运行或版本状态已变化，请确认最新状态后重试")
	switch action {
	case "primary":
		return b.controller.Primary()
	case "check":
		return b.controller.Check()
	case "retrySave":
		if target == "" || s.PendingSave != target {
			return changed
		}
		return b.controller.RetrySave(target)
	case "channel":
		return b.controller.SetChannel(target)
	case "historyLimit":
		limit, err := strconv.Atoi(target)
		if err != nil {
			return errors.New("历史保留数量须为整数")
		}
		return b.controller.SetHistoryLimit(limit)
	case "restart", "stop":
		if !s.Running || s.Active != expectedActive {
			return changed
		}
		if action == "restart" {
			return b.controller.Restart()
		}
		return b.controller.Stop()
	case "apply":
		if target == "" || s.Candidate != target || s.Active != expectedActive {
			return changed
		}
		return b.controller.Apply()
	case "rollback":
		if target == "" || !slices.Contains(s.History, target) || s.Active != expectedActive {
			return changed
		}
		return b.controller.Rollback(target)
	case "quit":
		if s.Active != expectedActive {
			return changed
		}
		if s.Running {
			if err := b.controller.Stop(); err != nil {
				return err
			}
		}
		b.closing = true
		b.quit()
		return nil
	default:
		return errors.New("未知操作")
	}
}

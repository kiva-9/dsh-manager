package launch

import (
	"context"
	"errors"
	"fmt"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/kiva-9/dsh-manager/launcher/internal/diagnostics"
)

// Controller serializes user actions but never holds mu across I/O. The tray
// can continue displaying the running version while npm prepares the target.
type Controller struct {
	mu                                       sync.Mutex
	rt                                       Runtime
	store                                    Store
	log                                      *diagnostics.Log
	selected                                 Selection
	proc                                     Process
	active                                   Package
	candidate, pendingSave, activity, detail string
	busy                                     bool
}

func New(rt Runtime, store Store, selected Selection, log *diagnostics.Log) *Controller {
	return &Controller{rt: rt, store: store, selected: selected, log: log}
}

func (c *Controller) Snapshot() Snapshot {
	c.mu.Lock()
	defer c.mu.Unlock()
	running := c.proc != nil && c.proc.Alive()
	active, detail := "", c.detail
	if running {
		active = c.active.Version
	} else if c.proc != nil && detail == "" && !c.busy {
		detail = "DSH Web 已退出，可重新启动"
	}
	return Snapshot{Selected: c.selected.Version, Active: active, Candidate: c.candidate, Channel: c.selected.Channel,
		Activity: c.activity, Detail: detail, Address: Address, PendingSave: c.pendingSave, History: slices.Clone(c.selected.rollbackHistory()),
		HistoryLimit: c.selected.historyLimit(), MaxHistoryLimit: MaxHistoryLimit, Running: running, Busy: c.busy}
}

func (c *Controller) Primary() error {
	return c.action("正在打开 DSH Web…", func(ctx context.Context) error {
		if c.proc != nil && c.proc.Alive() {
			return c.proc.Open()
		}
		version := c.selected.Version
		if version == "" {
			c.progress("正在查询官方 npm 渠道…")
			target, err := c.rt.Resolve(ctx, c.selected.Channel)
			if err != nil {
				return err
			}
			version = target
		}
		if err := c.switchVersion(ctx, version); err != nil {
			return err
		}
		return c.proc.Open()
	})
}

func (c *Controller) Restart() error {
	return c.action("正在准备重启…", func(ctx context.Context) error {
		// If persisting a previous switch failed, do not silently change versions.
		version := c.selected.Version
		if c.proc != nil && c.proc.Alive() && c.active.Version != "" {
			version = c.active.Version
		}
		if version == "" {
			return ErrNoSelection
		}
		return c.switchVersion(ctx, version)
	})
}

func (c *Controller) RetrySave(version string) error {
	return c.action("正在保存 DSH 版本…", func(context.Context) error {
		if version == "" || c.pendingSave != version {
			return errors.New("待保存的版本已变化，请确认最新状态后重试")
		}
		return c.saveVersion(version)
	})
}

func (c *Controller) Stop() error {
	return c.action("正在等待 DSH Web 停止…", c.stop)
}

func (c *Controller) Check() error {
	return c.action("正在检查官方 npm 渠道…", func(ctx context.Context) error {
		target, err := c.rt.Resolve(ctx, c.selected.Channel)
		if err != nil {
			return err
		}
		c.mu.Lock()
		defer c.mu.Unlock()
		if target == c.selected.Version {
			c.candidate = ""
			c.detail = fmt.Sprintf("已是 %s 渠道的版本 %s", c.selected.Channel, target)
		} else {
			c.candidate = target
			c.detail = fmt.Sprintf("%s 渠道提供 %s；确认后才切换", c.selected.Channel, target)
		}
		return nil
	})
}

func (c *Controller) SetChannel(channel string) error {
	return c.action("正在保存更新渠道…", func(context.Context) error {
		if !IsChannel(channel) {
			return errors.New("未知的 DSH 更新渠道")
		}
		selected := c.selected
		selected.Channel = channel
		if err := c.store.Save(selected); err != nil {
			return err
		}
		c.mu.Lock()
		c.selected, c.candidate = selected, ""
		c.detail = fmt.Sprintf("已切换到 %s 渠道；运行版本未变更", channel)
		c.mu.Unlock()
		return nil
	})
}

func (c *Controller) SetHistoryLimit(limit int) error {
	return c.action("正在保存历史保留数量…", func(context.Context) error {
		if limit < DefaultHistoryLimit || limit > MaxHistoryLimit {
			return fmt.Errorf("历史保留数量须为 %d 到 %d 的整数", DefaultHistoryLimit, MaxHistoryLimit)
		}
		selected := c.selected
		selected.HistoryLimit = limit
		selected.History = selected.rollbackHistory()
		if err := c.store.Save(selected); err != nil {
			return err
		}
		c.mu.Lock()
		c.selected = selected
		c.detail = fmt.Sprintf("已设置保留最近 %d 个可回退版本", limit)
		c.mu.Unlock()
		return nil
	})
}

func (c *Controller) Apply() error {
	return c.action("正在准备切换版本…", func(ctx context.Context) error {
		if c.candidate == "" {
			return errors.New("没有已确认的目标版本，请先检查更新")
		}
		return c.switchVersion(ctx, c.candidate)
	})
}

func (c *Controller) Rollback(version string) error {
	return c.action("正在准备回退…", func(ctx context.Context) error {
		if !slices.Contains(c.selected.rollbackHistory(), version) {
			return errors.New("该版本不在可回退历史中")
		}
		return c.switchVersion(ctx, version)
	})
}

func (c *Controller) action(activity string, work func(context.Context) error) (err error) {
	c.mu.Lock()
	if c.busy {
		c.mu.Unlock()
		return ErrBusy
	}
	c.busy, c.activity, c.detail = true, activity, ""
	c.mu.Unlock()
	c.log.Append("INFO", activity)
	defer func() {
		c.mu.Lock()
		c.busy, c.activity = false, ""
		if err != nil {
			c.detail = err.Error()
		}
		detail := c.detail
		c.mu.Unlock()
		if err != nil {
			c.log.Append("ERROR", detail)
		} else if detail != "" {
			c.log.Append("INFO", detail)
		} else {
			name := strings.TrimPrefix(strings.TrimSuffix(activity, "…"), "正在")
			c.log.Append("INFO", name+"完成")
		}
	}()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Minute)
	defer cancel()
	return work(ctx)
}

func (c *Controller) progress(text string) {
	c.mu.Lock()
	c.activity = text
	c.mu.Unlock()
	c.log.Append("INFO", text)
}

func (c *Controller) stop(ctx context.Context) error {
	if c.proc != nil && c.proc.Alive() {
		stopCtx, cancel := context.WithTimeout(ctx, 12*time.Second)
		defer cancel()
		if err := c.proc.Stop(stopCtx); err != nil {
			return err
		}
	}
	c.mu.Lock()
	c.proc, c.active = nil, Package{}
	c.mu.Unlock()
	return nil
}

func (c *Controller) switchVersion(ctx context.Context, target string) error {
	c.progress("正在准备官方 DSH " + target + "…")
	pkg, err := c.rt.Prepare(ctx, target)
	if err != nil {
		return err
	}
	if pkg.Version != target {
		return errors.New("已准备的版本与目标版本不符，未停止当前服务")
	}
	var previous Package
	if c.proc != nil && c.proc.Alive() {
		previous = c.active
	}
	c.progress("正在等待当前 DSH Web 停止…")
	if err := c.stop(ctx); err != nil {
		return err
	}
	c.progress("正在启动 DSH " + target + "…")
	if err := c.start(ctx, pkg); err != nil {
		if previous.Version == "" || (c.proc != nil && c.proc.Alive()) {
			return fmt.Errorf("启动 %s 失败：%w", target, err)
		}
		c.progress("正在恢复 DSH " + previous.Version + "…")
		if recoveryErr := c.start(context.WithoutCancel(ctx), previous); recoveryErr != nil {
			return fmt.Errorf("启动 %s 失败（%w）。恢复 %s 也失败（%w）", target, err, previous.Version, recoveryErr)
		}
		return fmt.Errorf("启动 %s 失败，已恢复运行版本 %s：%w", target, previous.Version, err)
	}
	return c.saveVersion(pkg.Version)
}

func (c *Controller) start(ctx context.Context, pkg Package) error {
	startCtx, cancel := context.WithTimeout(ctx, 45*time.Second)
	defer cancel()
	p, err := c.rt.Start(startCtx, pkg)
	c.mu.Lock()
	c.proc = p
	if err == nil {
		c.active = pkg
	}
	c.mu.Unlock()
	if err == nil {
		c.log.Append("INFO", "DSH Web 已就绪，运行版本 "+pkg.Version)
	}
	return err
}

func (c *Controller) saveVersion(version string) error {
	selected := c.selected
	if version != selected.Version {
		selected = withVersion(selected, version)
		if err := c.store.Save(selected); err != nil {
			c.mu.Lock()
			c.pendingSave = version
			c.mu.Unlock()
			return fmt.Errorf("未能保存 DSH 版本 %s：%w", version, err)
		}
	}
	c.mu.Lock()
	c.selected, c.pendingSave = selected, ""
	if c.candidate == version {
		c.candidate = ""
	}
	c.mu.Unlock()
	return nil
}

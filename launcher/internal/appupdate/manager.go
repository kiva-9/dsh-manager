package appupdate

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"

	"github.com/wailsapp/wails/v3/pkg/updater"
	"golang.org/x/mod/semver"
)

type Status struct {
	Version, Channel, Candidate, Message, Phase string
	Enabled, Busy, Ready                        bool
}

type engine interface {
	Check(context.Context) (*updater.Release, error)
	DownloadAndInstall(context.Context) error
	Restart(context.Context) error
	DownloadedPath() string
}

// Manager serializes checks, stage and restart. It deliberately does not call
// the Wails CheckAndInstall convenience UI, which couples discovery to a
// download and has a restart path that cannot coordinate our DSH process.
type Manager struct {
	mu          sync.Mutex
	engine      engine
	status      Status
	candidate   *updater.Release
	stageParent string
	handedOff   bool
}

func New(u *updater.Updater) *Manager {
	m := &Manager{status: Status{Version: BuildVersion, Channel: "dev", Phase: "disabled", Message: "此构建未配置 GitHub 更新。请先从 GitHub Releases 安装带更新签名的版本。"}}
	if !IsVersion(BuildVersion) {
		return m
	}
	m.status.Channel = "stable"
	if semver.Prerelease(BuildVersion) != "" {
		m.status.Channel = "preview"
	}
	key, err := ParsePublicKey(BuildPublicKey)
	if err != nil {
		return m
	}
	parent, err := installParent()
	if err != nil {
		m.status.Message = err.Error()
		return m
	}
	if err := u.Init(updater.Config{CurrentVersion: BuildVersion, PublicKey: key,
		Providers: []updater.Provider{newProvider(key)}, Window: updater.WindowNone}); err != nil {
		m.status.Message = "启动器更新组件初始化失败。"
		return m
	}
	m.engine = u
	m.stageParent = parent
	m.status.Enabled = true
	m.status.Phase = "idle"
	m.status.Message = "可检查 GitHub Releases 上的启动器版本。"
	return m
}

func installParent() (string, error) {
	executable, err := os.Executable()
	if err != nil {
		return "", err
	}
	file, err := filepath.EvalSymlinks(executable)
	if err != nil {
		return "", err
	}
	switch runtime.GOOS + "/" + runtime.GOARCH {
	case "windows/amd64":
		return filepath.Dir(file), nil
	case "darwin/arm64":
		dir := filepath.Dir(file)
		contents := filepath.Dir(dir)
		app := filepath.Dir(contents)
		if filepath.Base(dir) == "MacOS" && filepath.Base(contents) == "Contents" && filepath.Ext(app) == ".app" {
			return filepath.Dir(app), nil
		}
		return "", errors.New("请从完整的 DSH Manager.app 启动后再检查更新")
	default:
		return "", errors.New("当前平台不支持启动器自更新")
	}
}

func (m *Manager) Status() Status {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.status
}

func (m *Manager) Check() error {
	m.mu.Lock()
	if err := m.canStart(); err != nil {
		m.mu.Unlock()
		return err
	}
	if m.status.Ready {
		m.mu.Unlock()
		return errors.New("已有验证完成的更新，请先安装并重启启动器")
	}
	m.candidate = nil
	m.status.Candidate = ""
	m.start("checking", "正在检查 GitHub Releases…")
	m.mu.Unlock()
	ctx, cancel := context.WithTimeout(context.Background(), 25*time.Second)
	defer cancel()
	release, err := m.engine.Check(ctx)
	m.mu.Lock()
	defer m.mu.Unlock()
	m.status.Busy = false
	if err != nil {
		return m.fail("检查启动器更新", err)
	}
	if release == nil {
		m.status.Phase = "idle"
		m.status.Message = "没有适用于当前渠道的较新已签名版本。"
		return nil
	}
	m.candidate = release
	m.status.Candidate = release.Version
	m.status.Phase = "available"
	m.status.Message = "可下载已签名的启动器更新，不影响正在运行的 DSH Web。"
	return nil
}

func (m *Manager) Download(version string) error {
	m.mu.Lock()
	if err := m.canStart(); err != nil {
		m.mu.Unlock()
		return err
	}
	candidate := m.candidate
	if candidate == nil || candidate.Version != version || m.status.Ready {
		m.mu.Unlock()
		return errors.New("没有此候选更新，请重新检查")
	}
	m.start("downloading", "正在重新验证并下载启动器更新…")
	m.mu.Unlock()
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Minute)
	defer cancel()
	if err := m.revalidate(ctx, candidate); err != nil {
		return m.revalidationFailed(err)
	}
	err := m.engine.DownloadAndInstall(ctx)
	m.mu.Lock()
	defer m.mu.Unlock()
	m.status.Busy = false
	if err != nil {
		return m.fail("下载或校验启动器更新", err)
	}
	m.status.Ready = true
	m.status.Phase = "ready"
	m.status.Message = "更新已下载并通过验证。可以安装并重启启动器。"
	return nil
}

// Restart rechecks that the staged artifact is still published, then asks the
// caller to stop or reject any managed DSH work. Only then can Wails hand the
// update to its native replacement helper.
func (m *Manager) Restart(version string, beforeExit func() error) error {
	m.mu.Lock()
	if err := m.canStart(); err != nil {
		m.mu.Unlock()
		return err
	}
	candidate := m.candidate
	if candidate == nil || candidate.Version != version || !m.status.Ready {
		m.mu.Unlock()
		return errors.New("此启动器更新尚未下载或已变更")
	}
	m.start("restarting", "正在确认更新仍可安装…")
	m.mu.Unlock()
	ctx, cancel := context.WithTimeout(context.Background(), 25*time.Second)
	defer cancel()
	if err := m.revalidate(ctx, candidate); err != nil {
		return m.revalidationFailed(err)
	}
	if err := beforeExit(); err != nil {
		m.mu.Lock()
		defer m.mu.Unlock()
		m.status.Busy = false
		m.status.Phase = "ready"
		m.status.Message = err.Error()
		return err
	}
	m.mu.Lock()
	m.handedOff = true
	m.status.Message = "正在安装更新并重启启动器…"
	m.mu.Unlock()
	if err := m.engine.Restart(ctx); err != nil {
		m.mu.Lock()
		defer m.mu.Unlock()
		m.handedOff = false
		m.status.Busy = false
		return m.fail("启动安装程序", err)
	}
	return nil
}

var errOfferChanged = errors.New("GitHub 上可用的版本或更新包已变化，请重新检查")

func (m *Manager) revalidate(ctx context.Context, expected *updater.Release) error {
	result, err := m.engine.Check(ctx)
	if err != nil {
		return err
	}
	if !sameRelease(expected, result) {
		return errOfferChanged
	}
	return nil
}

func sameRelease(a, b *updater.Release) bool {
	return a != nil && b != nil && a.Verification != nil && b.Verification != nil &&
		a.Version == b.Version && a.Artifact == b.Artifact && a.Verification.DigestAlgo == b.Verification.DigestAlgo &&
		a.Verification.SignatureAlgo == b.Verification.SignatureAlgo && bytes.Equal(a.Verification.Digest, b.Verification.Digest) &&
		bytes.Equal(a.Verification.Signature, b.Verification.Signature)
}

func (m *Manager) revalidationFailed(err error) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.status.Busy = false
	if errors.Is(err, errOfferChanged) || errors.Is(err, errTrust) {
		m.candidate = nil
		m.status.Candidate = ""
		m.status.Ready = false
		m.clean()
	}
	// On a transient failure, keep the locally staged bytes but do not install
	// them until another successful check resolves the same signed release.
	return m.fail("验证 GitHub 上的更新", err)
}

func (m *Manager) canStart() error {
	if !m.status.Enabled {
		return errors.New(m.status.Message)
	}
	if m.status.Busy || m.handedOff {
		return errors.New("启动器更新正在进行，请稍后重试")
	}
	return nil
}

func (m *Manager) start(phase, message string) {
	m.status.Busy = true
	m.status.Phase = phase
	m.status.Message = message
}

func (m *Manager) fail(action string, err error) error {
	m.status.Phase = "error"
	m.status.Message = fmt.Sprintf("%s失败：%v", action, err)
	return errors.New(m.status.Message)
}

// Close discards only Wails' known staging directory beside this app, never
// the actual installation, and never anything given to the replacement helper.
func (m *Manager) Close() {
	m.mu.Lock()
	defer m.mu.Unlock()
	if !m.status.Busy && !m.handedOff {
		m.clean()
	}
}

func (m *Manager) clean() {
	if m.engine == nil || m.stageParent == "" {
		return
	}
	file := m.engine.DownloadedPath()
	stage := filepath.Dir(file)
	base := filepath.Base(file)
	if filepath.IsAbs(file) && filepath.Dir(stage) == m.stageParent && strings.HasPrefix(filepath.Base(stage), "wails-update-") &&
		(base == WindowsAsset || base == bundleName) {
		_ = os.RemoveAll(stage)
	}
}

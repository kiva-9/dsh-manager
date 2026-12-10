package official

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"time"

	"github.com/kiva-9/dsh-manager/launcher/internal/diagnostics"
	"github.com/kiva-9/dsh-manager/launcher/internal/launch"
)

const registry = "https://registry.npmjs.org/"
const packageName = "@deepseek-ai/dsh"
const shimMarker = "DSH Manager dsh shim"

// Runtime owns the one DSH program that this machine runs. Versions are
// installed under the user's standard data directory (XDG_DATA_HOME/dsh or
// ~/.local/share/dsh), and the selected entry is published as the user's dsh
// command so the terminal and the manager always execute the same files.
// The program does not live under the launcher's own state directory.
type Runtime struct {
	StateDir, Workspace string
	OpenURL             func(string) error
	Log                 *diagnostics.Log
}

func (r Runtime) Resolve(ctx context.Context, channel string) (string, error) {
	if !launch.IsChannel(channel) {
		return "", errors.New("未知的 DSH 更新渠道")
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, registry+"-/package/@deepseek-ai%2Fdsh/dist-tags", nil)
	if err != nil {
		return "", err
	}
	client := http.Client{Timeout: 12 * time.Second, CheckRedirect: noRedirect}
	response, err := client.Do(req)
	if err != nil {
		return "", errors.New("无法连接官方 npm Registry，请检查网络后重试")
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return "", fmt.Errorf("官方 npm Registry 返回 HTTP %d", response.StatusCode)
	}
	data, err := io.ReadAll(io.LimitReader(response.Body, (16<<10)+1))
	var tags map[string]string
	if err != nil || len(data) > 16<<10 || json.Unmarshal(data, &tags) != nil || !launch.IsVersion(tags[channel]) {
		return "", fmt.Errorf("官方 Registry 未返回有效的 %s 渠道版本", channel)
	}
	return tags[channel], nil
}

func (r Runtime) Prepare(ctx context.Context, version string) (launch.Package, error) {
	if !launch.IsVersion(version) {
		return launch.Package{}, errors.New("无效的 DSH 精确版本")
	}
	node, npm, err := tools()
	if err != nil {
		return launch.Package{}, err
	}
	root, err := programRoot()
	if err != nil {
		return launch.Package{}, err
	}
	versions := filepath.Join(root, "versions")
	target := filepath.Join(versions, version)
	if _, err := os.Stat(target); errors.Is(err, os.ErrNotExist) {
		// The first 3.1.x build kept programs under the launcher state. Move
		// that one version to the standard location instead of downloading it
		// again; no web process is running during a launcher update.
		if err := r.migrateLegacyRuntime(version, target); err != nil && r.Log != nil {
			r.Log.Append("INFO", "未能迁移旧的 DSH 程序目录："+err.Error())
		}
	}
	if _, err := os.Stat(target); err == nil {
		entry, ok := installedEntry(target, version)
		if !ok {
			return launch.Package{}, fmt.Errorf("DSH %s 的程序目录不完整；请删除 %s 后重试", version, target)
		}
		if err := checkVersion(ctx, node, entry, version, r.Workspace); err != nil {
			return launch.Package{}, err
		}
		return launch.Package{Version: version, Node: node, Entry: entry}, nil
	} else if !errors.Is(err, os.ErrNotExist) {
		return launch.Package{}, fmt.Errorf("无法检查 DSH %s 的程序目录：%w", version, err)
	}
	if err := os.MkdirAll(versions, 0o700); err != nil {
		return launch.Package{}, fmt.Errorf("无法创建 DSH 程序目录：%w", err)
	}
	staging, err := os.MkdirTemp(root, "staging-")
	if err != nil {
		return launch.Package{}, fmt.Errorf("无法准备 DSH %s 的安装目录：%w", version, err)
	}
	defer os.RemoveAll(staging)
	if err := install(ctx, node, npm, staging, version); err != nil {
		return launch.Package{}, err
	}
	entry, ok := installedEntry(staging, version)
	if !ok {
		return launch.Package{}, fmt.Errorf("npm 未提供经过版本检查的官方 DSH %s 入口", version)
	}
	if err := checkVersion(ctx, node, entry, version, r.Workspace); err != nil {
		return launch.Package{}, err
	}
	if err := os.Rename(staging, target); err != nil {
		return launch.Package{}, fmt.Errorf("无法发布 DSH %s 的程序目录：%w", version, err)
	}
	entry, ok = installedEntry(target, version)
	if !ok {
		return launch.Package{}, fmt.Errorf("npm 未提供经过版本检查的官方 DSH %s 入口", version)
	}
	if err := checkVersion(ctx, node, entry, version, r.Workspace); err != nil {
		return launch.Package{}, err
	}
	return launch.Package{Version: version, Node: node, Entry: entry}, nil
}

// programRoot is the user's standard data directory for the dsh program. It is
// deliberately outside the launcher's state so the command survives a manager
// uninstall or reset.
func programRoot() (string, error) {
	if runtime.GOOS == "windows" {
		if dir := strings.TrimSpace(os.Getenv("LOCALAPPDATA")); dir != "" && filepath.IsAbs(dir) {
			return filepath.Join(dir, "dsh"), nil
		}
		dir, err := os.UserConfigDir()
		if err != nil {
			return "", errors.New("无法确定当前用户的程序目录")
		}
		return filepath.Join(dir, "dsh"), nil
	}
	if dir := strings.TrimSpace(os.Getenv("XDG_DATA_HOME")); dir != "" && filepath.IsAbs(dir) {
		return filepath.Join(dir, "dsh"), nil
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return "", errors.New("无法确定当前用户的主目录")
	}
	return filepath.Join(home, ".local", "share", "dsh"), nil
}

func (r Runtime) migrateLegacyRuntime(version, target string) error {
	legacy := filepath.Join(r.StateDir, "runtime", "versions", version)
	if _, ok := installedEntry(legacy, version); !ok {
		return nil
	}
	if err := os.MkdirAll(filepath.Dir(target), 0o700); err != nil {
		return err
	}
	if err := os.Rename(legacy, target); err != nil {
		return err
	}
	_ = os.Remove(filepath.Join(r.StateDir, "runtime", "versions"))
	_ = os.Remove(filepath.Join(r.StateDir, "runtime"))
	return nil
}

func install(ctx context.Context, node, npm, directory, version string) error {
	cmd := exec.CommandContext(ctx, node, npm, "--registry="+registry, "--@deepseek-ai:registry="+registry,
		"--engine-strict", "--ignore-scripts", "--no-audit", "--no-fund",
		"install", "--prefix="+directory, "--no-save", "--package-lock=false", packageName+"@"+version)
	cmd.Dir = directory
	cmd.Env = toolEnv(node)
	hideWindow(cmd)
	stderr := &boundedOutput{max: 32 << 10}
	cmd.Stdout, cmd.Stderr = io.Discard, stderr
	if err := cmd.Run(); err != nil {
		switch {
		case ctx.Err() != nil:
			return errors.New("准备 DSH 超时，当前 Web 未停止")
		case strings.Contains(stderr.String(), "EBADENGINE"):
			return fmt.Errorf("当前 Node.js 不兼容 DSH %s；请按官方 npm 包的 Node 要求更新后重试", version)
		default:
			return fmt.Errorf("npm 无法准备 DSH %s，请检查网络、Node/npm 和 npm 缓存权限", version)
		}
	}
	return nil
}

func checkVersion(ctx context.Context, node, entry, version, workspace string) error {
	checkCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	check := exec.CommandContext(checkCtx, node, entry, "--version")
	check.Dir, check.Env = workspace, toolEnv(node)
	hideWindow(check)
	out := &boundedOutput{max: 4096}
	check.Stdout = out
	if err := check.Run(); err != nil || out.overflow || !reportsVersion(out.String(), version) {
		return fmt.Errorf("官方 CLI 未确认版本 %s，没有切换程序", version)
	}
	return nil
}

// installedEntry returns the official CLI entry when directory holds exactly
// the requested package. It never executes the program.
func installedEntry(directory, version string) (string, bool) {
	root := filepath.Join(directory, "node_modules", "@deepseek-ai", "dsh")
	file, err := os.Open(filepath.Join(root, "package.json"))
	if err != nil {
		return "", false
	}
	data, err := io.ReadAll(io.LimitReader(file, (128<<10)+1))
	file.Close()
	var pkg struct {
		Name, Version string
		Bin           map[string]string
	}
	if err != nil || len(data) > 128<<10 || json.Unmarshal(data, &pkg) != nil ||
		pkg.Name != packageName || pkg.Version != version || pkg.Bin["dsh"] != "lib/bin.js" {
		return "", false
	}
	entry := filepath.Join(root, "lib", "bin.js")
	if info, err := os.Stat(entry); err != nil || !info.Mode().IsRegular() {
		return "", false
	}
	return entry, true
}

// Publish points the user's dsh command at entry. It only replaces a shim this
// manager published or a DSH Manager 2.x helper; another program's dsh is left
// untouched and reported as a conflict.
func (r Runtime) Publish(node, entry string) (string, error) {
	shim, err := r.shimPath()
	if err != nil {
		return "", err
	}
	if err := writeShim(shim, node, entry); err != nil {
		return "", err
	}
	return shim, nil
}

func (r Runtime) shimPath() (string, error) {
	home, err := os.UserHomeDir()
	if err != nil {
		return "", errors.New("无法确定当前用户的主目录")
	}
	local := filepath.Join(home, ".local", "bin", shimName())
	if _, err := os.Lstat(local); err == nil {
		if r.ownedShim(local) {
			return local, nil
		}
		return "", fmt.Errorf("已存在其他程序安装的 dsh 命令（%s），Manager 不会覆盖它；请先移除或改名后再切换版本", local)
	} else if !errors.Is(err, os.ErrNotExist) {
		return "", fmt.Errorf("无法检查 dsh 命令：%w", err)
	}
	if global, err := r.npmGlobalBin(); err == nil {
		candidate := filepath.Join(global, shimName())
		if _, err := os.Lstat(candidate); err == nil {
			if r.ownedShim(candidate) {
				return candidate, nil
			}
			return "", fmt.Errorf("已存在其他程序安装的 dsh 命令（%s），Manager 不会覆盖它", candidate)
		} else if errors.Is(err, os.ErrNotExist) && writableDir(global) {
			return candidate, nil
		}
	}
	directory := filepath.Dir(local)
	if err := os.MkdirAll(directory, 0o700); err == nil && writableDir(directory) {
		return local, nil
	}
	return "", errors.New("找不到可写的 dsh 命令目录；请检查 Node/npm 安装和用户目录权限")
}

func (r Runtime) npmGlobalBin() (string, error) {
	node, npm, err := tools()
	if err != nil {
		return "", err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, node, npm, "prefix", "-g")
	cmd.Dir, cmd.Env = r.StateDir, toolEnv(node)
	hideWindow(cmd)
	out := &boundedOutput{max: 4096}
	cmd.Stdout = out
	if err := cmd.Run(); err != nil || out.overflow {
		return "", errors.New("无法读取 npm 全局目录")
	}
	prefix := strings.TrimSpace(out.String())
	if !filepath.IsAbs(prefix) {
		return "", errors.New("npm 全局目录不是绝对路径")
	}
	if runtime.GOOS == "windows" {
		return prefix, nil
	}
	return filepath.Join(prefix, "bin"), nil
}

func shimName() string {
	if runtime.GOOS == "windows" {
		return "dsh.cmd"
	}
	return "dsh"
}

func (r Runtime) ownedShim(path string) bool {
	info, err := os.Lstat(path)
	if err != nil {
		return false
	}
	if info.Mode()&os.ModeSymlink != 0 {
		target, err := os.Readlink(path)
		if err != nil {
			return false
		}
		if !filepath.IsAbs(target) {
			target = filepath.Join(filepath.Dir(path), target)
		}
		target = filepath.Clean(target)
		roots := make([]string, 0, 2)
		if root, err := programRoot(); err == nil {
			roots = append(roots, root)
		}
		// Recognize the stopgap layout this launcher used before 3.1.2.
		roots = append(roots, filepath.Join(r.StateDir, "runtime"))
		for _, root := range roots {
			if target == root || strings.HasPrefix(target, root+string(os.PathSeparator)) {
				return true
			}
		}
		return strings.HasSuffix(target, "DSHNodeHelper") &&
			(strings.Contains(target, "com.dshmanager.app") || strings.Contains(target, "DSHManager") || strings.Contains(target, "DSH Manager"))
	}
	if info.Mode().IsRegular() {
		file, err := os.Open(path)
		if err != nil {
			return false
		}
		defer file.Close()
		data, err := io.ReadAll(io.LimitReader(file, 4096))
		return err == nil && bytes.Contains(data, []byte(shimMarker))
	}
	return false
}

func writeShim(path, node, entry string) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return fmt.Errorf("无法创建 dsh 命令目录：%w", err)
	}
	tmp := fmt.Sprintf("%s.tmp-%d", path, os.Getpid())
	_ = os.Remove(tmp)
	if runtime.GOOS == "windows" {
		body := "@echo off\r\nrem " + shimMarker + "\r\n\"" + node + "\" \"" + entry + "\" %*\r\n"
		if err := os.WriteFile(tmp, []byte(body), 0o700); err != nil {
			return fmt.Errorf("无法写入 dsh 命令：%w", err)
		}
	} else if err := os.Symlink(entry, tmp); err != nil {
		return fmt.Errorf("无法创建 dsh 命令：%w", err)
	}
	if runtime.GOOS == "windows" {
		_ = os.Remove(path)
	}
	if err := os.Rename(tmp, path); err != nil {
		_ = os.Remove(tmp)
		return fmt.Errorf("无法更新 dsh 命令：%w", err)
	}
	return nil
}

func writableDir(dir string) bool {
	info, err := os.Stat(dir)
	if err != nil || !info.IsDir() {
		return false
	}
	file, err := os.CreateTemp(dir, ".dsh-write-*")
	if err != nil {
		return false
	}
	name := file.Name()
	file.Close()
	_ = os.Remove(name)
	return true
}

// pruneVersions keeps the running version and the most recently used other
// version. The latter lets a terminal dsh that started just before a switch
// finish cleanly and keeps instant rollback available.
func (r Runtime) pruneVersions(current string) {
	root, err := programRoot()
	if err != nil {
		return
	}
	versions := filepath.Join(root, "versions")
	entries, err := os.ReadDir(versions)
	if err != nil {
		return
	}
	var previous string
	var previousTime time.Time
	for _, entry := range entries {
		name := entry.Name()
		if name == current || !entry.IsDir() || !launch.IsVersion(name) {
			continue
		}
		info, err := entry.Info()
		if err == nil && info.ModTime().After(previousTime) {
			previous, previousTime = name, info.ModTime()
		}
	}
	for _, entry := range entries {
		name := entry.Name()
		if !entry.IsDir() || name == current || name == previous {
			continue
		}
		if strings.HasPrefix(name, "staging-") || launch.IsVersion(name) {
			_ = os.RemoveAll(filepath.Join(versions, name))
		}
	}
}

func tools() (string, string, error) {
	node, err := exec.LookPath("node")
	if errors.Is(err, exec.ErrDot) {
		return "", "", errors.New("不能从当前目录使用 Node.js，请将官方 Node.js 加入系统 PATH")
	}
	if err != nil && runtime.GOOS == "darwin" {
		for _, candidate := range []string{"/opt/homebrew/bin/node", "/usr/local/bin/node"} {
			if info, e := os.Stat(candidate); e == nil && info.Mode().IsRegular() && info.Mode().Perm()&0o111 != 0 {
				node, err = candidate, nil
				break
			}
		}
	}
	if err != nil || !filepath.IsAbs(node) {
		return "", "", errors.New("没有找到 Node.js，请先安装官方 Node.js 和 npm，然后重新打开启动器")
	}
	candidates := []string{filepath.Join(filepath.Dir(node), "node_modules", "npm", "bin", "npm-cli.js"),
		filepath.Join(filepath.Dir(node), "..", "lib", "node_modules", "npm", "bin", "npm-cli.js")}
	if cmd, err := exec.LookPath("npm"); err == nil {
		if resolved, err := filepath.EvalSymlinks(cmd); err == nil && filepath.Base(resolved) == "npm-cli.js" {
			candidates = append(candidates, resolved)
		}
		candidates = append(candidates, filepath.Join(filepath.Dir(cmd), "node_modules", "npm", "bin", "npm-cli.js"))
	}
	if resolved, err := filepath.EvalSymlinks(node); err == nil {
		candidates = append(candidates, filepath.Join(filepath.Dir(resolved), "..", "lib", "node_modules", "npm", "bin", "npm-cli.js"))
	}
	for _, npm := range candidates {
		if info, err := os.Stat(npm); err == nil && info.Mode().IsRegular() {
			return node, npm, nil
		}
	}
	return "", "", errors.New("找到了 Node.js，但未找到配套的 npm，请检查 Node.js 安装")
}

func toolEnv(node string) []string {
	// Preserve the caller's environment. Include the resolved Node directory
	// only when a GUI launch did not inherit it (e.g. Homebrew on macOS).
	env := os.Environ()
	if _, err := exec.LookPath("node"); err == nil {
		return env
	}
	return append(env, "PATH="+filepath.Dir(node)+string(os.PathListSeparator)+os.Getenv("PATH"))
}

func reportsVersion(output, expected string) bool {
	fields := strings.Fields(output)
	return len(fields) == 1 && strings.TrimPrefix(fields[0], "v") == expected ||
		len(fields) == 2 && strings.EqualFold(fields[0], "dsh") && strings.TrimPrefix(fields[1], "v") == expected
}

func noRedirect(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }

type boundedOutput struct {
	buf      bytes.Buffer
	max      int
	overflow bool
}

func (b *boundedOutput) String() string { return b.buf.String() }

func (b *boundedOutput) Write(p []byte) (int, error) {
	if len(p) > b.max-b.buf.Len() {
		b.overflow = true
	}
	if room := b.max - b.buf.Len(); room > 0 {
		_, _ = b.buf.Write(p[:min(room, len(p))])
	}
	return len(p), nil
}

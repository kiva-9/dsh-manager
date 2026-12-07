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

// Runtime does not own DSH data or version directories. It uses the user's
// Node/npm, npm's usual cache, and the environment of an official Web launch.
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
	// npm exec adds its selected package's bin directory to PATH. Query that
	// PATH with a fixed command, then validate the package manifest and run its
	// exact entry directly. No global dsh shim is executed or overwritten.
	cmd := exec.CommandContext(ctx, node, npm, "--registry="+registry, "--@deepseek-ai:registry="+registry,
		"--engine-strict", "--ignore-scripts", "--no-audit", "--no-fund", "exec", "--yes",
		"--package="+packageName+"@"+version, "--", "node", "--print", "process.env.PATH")
	cmd.Dir = r.StateDir
	cmd.Env = toolEnv(node)
	hideWindow(cmd)
	paths := &boundedOutput{max: 64 << 10}
	diagnostics := &boundedOutput{max: 32 << 10}
	cmd.Stdout, cmd.Stderr = paths, diagnostics
	if err := cmd.Run(); err != nil {
		switch {
		case ctx.Err() != nil:
			return launch.Package{}, errors.New("准备 DSH 超时，当前 Web 未停止")
		case strings.Contains(diagnostics.String(), "EBADENGINE"):
			return launch.Package{}, fmt.Errorf("当前 Node.js 不兼容 DSH %s；请按官方 npm 包的 Node 要求更新后重试", version)
		default:
			return launch.Package{}, fmt.Errorf("npm 无法准备 DSH %s，请检查网络、Node/npm 和 npm 缓存权限", version)
		}
	}
	if paths.overflow {
		return launch.Package{}, errors.New("npm 返回的命令搜索路径过长，无法安全选择版本")
	}
	entry, err := selectEntry(paths.String(), version)
	if err != nil {
		return launch.Package{}, err
	}
	checkCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	check := exec.CommandContext(checkCtx, node, entry, "--version")
	check.Dir, check.Env = r.Workspace, toolEnv(node)
	hideWindow(check)
	out := &boundedOutput{max: 4096}
	check.Stdout = out
	if err := check.Run(); err != nil || out.overflow || !reportsVersion(out.String(), version) {
		return launch.Package{}, fmt.Errorf("官方 CLI 未确认版本 %s，没有切换程序", version)
	}
	return launch.Package{Version: version, Node: node, Entry: entry}, nil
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

func selectEntry(searchPath, version string) (string, error) {
	for _, dir := range filepath.SplitList(strings.TrimSpace(searchPath)) {
		if !filepath.IsAbs(dir) || filepath.Base(dir) != ".bin" || filepath.Base(filepath.Dir(dir)) != "node_modules" {
			continue
		}
		root := filepath.Join(filepath.Dir(dir), "@deepseek-ai", "dsh")
		file, err := os.Open(filepath.Join(root, "package.json"))
		if err != nil {
			continue
		}
		data, err := io.ReadAll(io.LimitReader(file, (128<<10)+1))
		file.Close()
		var pkg struct {
			Name, Version string
			Bin           map[string]string
		}
		if err != nil || len(data) > 128<<10 || json.Unmarshal(data, &pkg) != nil || pkg.Name != packageName || pkg.Version != version || pkg.Bin["dsh"] != "lib/bin.js" {
			continue
		}
		entry := filepath.Join(root, "lib", "bin.js")
		if info, err := os.Stat(entry); err == nil && info.Mode().IsRegular() {
			return entry, nil
		}
	}
	return "", fmt.Errorf("npm 未提供经过版本检查的官方 DSH %s 入口", version)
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

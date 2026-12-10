// dsh-smoke verifies the Go launcher with real official packages in disposable
// user, npm, DSH, and workspace directories. It never opens the user's browser.
package main

import (
	"context"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	"github.com/kiva-9/dsh-manager/launcher/internal/diagnostics"
	"github.com/kiva-9/dsh-manager/launcher/internal/launch"
	"github.com/kiva-9/dsh-manager/launcher/internal/official"
)

const old = "0.2.2-rc.5"
const newer = "0.2.3-alpha.4"

type pinned struct{ official.Runtime }

func (p pinned) Resolve(_ context.Context, channel string) (string, error) {
	if channel == "alpha" {
		return newer, nil
	}
	return old, nil
}

func main() {
	if len(os.Args) != 2 || os.Args[1] != "--isolated" {
		fmt.Fprintln(os.Stderr, "usage: dsh-smoke --isolated")
		os.Exit(2)
	}
	if err := run(); err != nil {
		fmt.Fprintln(os.Stderr, "FAIL:", err)
		os.Exit(1)
	}
}

func run() error {
	root, err := os.MkdirTemp("", "dsh-go-smoke-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(root)
	node, err := exec.LookPath("node")
	if err != nil {
		return errors.New("official Node/npm must be on PATH for smoke")
	}
	for _, name := range []string{"home", "roaming", "local", "tmp", "dsh", "agents/skills/continuity", "manager", "npm-global/bin", "测试 工作区"} {
		if err := os.MkdirAll(filepath.Join(root, filepath.FromSlash(name)), 0o700); err != nil {
			return err
		}
	}
	if err := isolatedEnvironment(root, node); err != nil {
		return err
	}
	instructions := filepath.Join(root, "dsh", "AGENTS.md")
	skill := filepath.Join(root, "agents", "skills", "continuity", "SKILL.md")
	if err := os.WriteFile(instructions, []byte("# Initial state\n"), 0o600); err != nil {
		return err
	}
	const skillBody = "---\nname: continuity\ndescription: An isolated smoke-test fixture.\n---\nNo tools are needed.\n"
	if err := os.WriteFile(skill, []byte(skillBody), 0o600); err != nil {
		return err
	}

	var entries []string
	store := launch.FileStore{Directory: filepath.Join(root, "manager")}
	logs := diagnostics.New(filepath.Join(store.Directory, "logs"))
	rt := pinned{official.Runtime{StateDir: store.Directory, Workspace: filepath.Join(root, "测试 工作区"),
		Log: logs.DSH, OpenURL: func(u string) error { entries = append(entries, u); return nil }}}
	c := launch.New(rt, store, launch.Selection{Channel: "latest"}, logs.Manager)
	defer c.Stop()

	// If the fixed port is available, occupy it ourselves and prove the real
	// backend refuses to attach or change ports without invoking Node at all.
	crowded, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1), Port: 43827})
	if err != nil {
		return errors.New("TCP 43827 is in use; smoke did not start or stop any DSH processes")
	}
	defer crowded.Close()
	_, conflict := rt.Start(context.Background(), launch.Package{})
	if conflict == nil || !strings.Contains(conflict.Error(), "43827") {
		return errors.New("did not reject the occupied fixed port")
	}
	if err := crowded.SetDeadline(time.Now().Add(2 * time.Second)); err != nil {
		return err
	}
	conn, err := net.DialTimeout("tcp4", crowded.Addr().String(), time.Second)
	if err != nil {
		return errors.New("the occupied port's listener was altered")
	}
	accepted, err := crowded.AcceptTCP()
	conn.Close()
	if err != nil {
		return fmt.Errorf("the occupied port stopped accepting connections: %w", err)
	}
	accepted.Close()
	crowded.Close()
	fmt.Println("PASS fixed-port conflict left its existing listener alone")

	fmt.Println("Preparing official DSH fixed versions in the isolated npm cache")
	if err := c.Primary(); err != nil {
		return err
	}
	if len(entries) != 1 {
		return errors.New("initial start did not request exactly one browser handoff")
	}
	t := &http.Transport{DialContext: (&net.Dialer{Timeout: 2 * time.Second}).DialContext}
	defer t.CloseIdleConnections()
	client := &http.Client{Transport: t, Timeout: 5 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	anonymous, err := client.Get(launch.Address)
	if err != nil {
		return errors.New("could not inspect the anonymous official endpoint")
	}
	anonymous.Body.Close()
	if anonymous.StatusCode != 401 {
		return fmt.Errorf("anonymous endpoint returned HTTP %d", anonymous.StatusCode)
	}
	auth, err := client.Get(entries[0])
	if err != nil {
		return errors.New("official browser authentication did not respond")
	}
	auth.Body.Close()
	cookies := auth.Cookies()
	if auth.StatusCode != 303 || len(cookies) == 0 {
		return errors.New("official browser authentication did not set a Cookie")
	}

	verify := func(name, version string) error {
		state := c.Snapshot()
		if !state.Running || state.Active != version || state.Selected != version {
			return fmt.Errorf("wrong launch selection during %s", name)
		}
		req, err := http.NewRequest(http.MethodGet, launch.Address, nil)
		if err != nil {
			return err
		}
		for _, cookie := range cookies {
			req.AddCookie(cookie)
		}
		response, err := client.Do(req)
		if err != nil {
			return fmt.Errorf("could not load Web after %s", name)
		}
		response.Body.Close()
		if response.StatusCode != 200 || !strings.HasPrefix(response.Header.Get("Content-Type"), "text/html") {
			return fmt.Errorf("%s returned HTTP %d with the original Cookie", name, response.StatusCode)
		}
		fmt.Printf("PASS %s %s HTTP 200 at %s\n", name, version, launch.Address)
		return nil
	}
	if err := verify("initial", old); err != nil {
		return err
	}
	if err := c.Restart(); err != nil {
		return err
	}
	if err := verify("restart", old); err != nil {
		return err
	}
	if err := c.SetChannel("alpha"); err != nil {
		return err
	}
	if err := c.Check(); err != nil {
		return err
	}
	if err := c.Apply(); err != nil {
		return err
	}
	if err := verify("update", newer); err != nil {
		return err
	}
	const changed = "# Edited after the update\n"
	if err := os.WriteFile(instructions, []byte(changed), 0o600); err != nil {
		return err
	}
	if err := c.Rollback(old); err != nil {
		return err
	}
	if err := verify("rollback", old); err != nil {
		return err
	}
	for file, expected := range map[string]string{instructions: changed, skill: skillBody} {
		if got, err := os.ReadFile(file); err != nil || string(got) != expected {
			return errors.New("version switch altered the isolated DSH data")
		}
	}
	if len(entries) != 1 {
		return errors.New("restart or version switch tried to open another browser tab")
	}
	if err := c.Stop(); err != nil {
		return err
	}
	listener, err := net.Listen("tcp4", "127.0.0.1:43827")
	if err != nil {
		return errors.New("stop did not release the fixed endpoint")
	}
	listener.Close()
	fmt.Println("PASS test data preserved; original Cookie accepted; exactly one browser handoff; fixed port released")
	entry, err := url.Parse(entries[0])
	if err != nil {
		return errors.New("cannot verify the captured logs against the browser handoff")
	}
	dsh, manager := logs.DSH.Recent(), logs.Manager.Recent()
	token := entry.Query().Get("token")
	if dsh.Error != "" || manager.Error != "" || !strings.Contains(dsh.Text, "DSH Web 已输出启动入口") ||
		!strings.Contains(manager.Text, "DSH Web 已就绪，运行版本 "+newer) ||
		token != "" && (strings.Contains(dsh.Text, token) || strings.Contains(manager.Text, token)) {
		return errors.New("diagnostic streams are missing entries or contain the browser handoff token")
	}
	fmt.Println("PASS DSH and Manager logs capture the lifecycle and omit the browser handoff token")
	return nil
}

func isolatedEnvironment(root, node string) error {
	keep := map[string]string{}
	for _, key := range []string{"SYSTEMROOT", "WINDIR", "SYSTEMDRIVE", "COMSPEC", "PATHEXT", "PROGRAMFILES", "PROGRAMFILES(X86)", "NUMBER_OF_PROCESSORS", "PROCESSOR_ARCHITECTURE"} {
		if value, exists := os.LookupEnv(key); exists {
			keep[key] = value
		}
	}
	os.Clearenv()
	bins := []string{filepath.Dir(node), "/usr/bin", "/bin"}
	if win := keep["SYSTEMROOT"]; win != "" {
		bins = append(bins, filepath.Join(win, "System32"), filepath.Join(win, "System32", "WindowsPowerShell", "v1.0"), win)
	}
	keep["PATH"] = strings.Join(bins, string(os.PathListSeparator))
	for key, dir := range map[string]string{"HOME": "home", "USERPROFILE": "home", "APPDATA": "roaming", "LOCALAPPDATA": "local", "TMP": "tmp", "TEMP": "tmp", "TMPDIR": "tmp", "DSH_HOME": "dsh", "DSH_AGENTS_HOME": "agents", "npm_config_cache": "npm-cache", "npm_config_prefix": "npm-global"} {
		keep[key] = filepath.Join(root, dir)
	}
	keep["DSH_TELEMETRY_MODE"], keep["DSH_TELEMETRY_DISABLED"] = "DISABLED", "1"
	for key, value := range keep {
		if err := os.Setenv(key, value); err != nil {
			return err
		}
	}
	return nil
}

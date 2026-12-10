package official

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	"github.com/kiva-9/dsh-manager/launcher/internal/diagnostics"
)

func TestStopBridgeDoesNotStopCLIChildren(t *testing.T) {
	node, err := exec.LookPath("node")
	if err != nil {
		t.Skip("Node.js is needed to exercise the stop preload")
	}
	entry := filepath.Join(t.TempDir(), "web.mjs")
	if err := os.WriteFile(entry, []byte(`
import { spawnSync } from 'node:child_process';
const child = spawnSync(process.execPath, [
  ...process.execArgv, '-e', "setTimeout(() => console.log('plugin ran'), 60)",
], { stdio: ['ignore', 'pipe', 'pipe'], encoding: 'utf8' });
console.log('plugin exit=' + child.status + ' output=' + child.stdout.trim());
process.on('SIGINT', () => {
  console.log('web stopped');
  process.exit(0);
});
setInterval(() => {}, 1000);
`), 0o600); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, node, stopBridgeImport, entry)
	cmd.Env = append(os.Environ(), stopBridgeEnv+"=1")
	stdin, err := cmd.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() {
		cancel()
		_ = cmd.Wait()
	}()
	lines := bufio.NewScanner(stdout)
	if !lines.Scan() || lines.Text() != "plugin exit=0 output=plugin ran" {
		t.Fatalf("inherited preload interfered with the plugin command: %q (%v)", lines.Text(), lines.Err())
	}
	if _, err := io.WriteString(stdin, "stop\n"); err != nil {
		t.Fatal(err)
	}
	if err := stdin.Close(); err != nil {
		t.Fatal(err)
	}
	if !lines.Scan() || lines.Text() != "web stopped" {
		t.Fatalf("the Web process did not handle the stop request: %q (%v)", lines.Text(), lines.Err())
	}
	if lines.Scan() || lines.Err() != nil {
		t.Fatalf("unexpected output after stopping: %q (%v)", lines.Text(), lines.Err())
	}
	if err := cmd.Wait(); err != nil {
		t.Fatal(err)
	}
}

func TestEntryRejectsUnexpectedOriginOrCredentials(t *testing.T) {
	for _, addr := range []string{
		"http://127.0.0.1:43827/?token=fixture",
		"http://127.0.0.1:43827/",
	} {
		if parseEntry("dsh web: "+addr) == nil {
			t.Fatalf("rejected %s", addr)
		}
	}
	for _, addr := range []string{
		"http://localhost:43827/?token=fixture", "http://127.0.0.1/?token=fixture", "https://127.0.0.1:43827/?token=fixture",
		"http://127.0.0.1:43827.evil.test/?token=fixture", "http://user@127.0.0.1:43827/?token=fixture",
		"http://127.0.0.1:43827/?token=foo&token=bar", "http://127.0.0.1:43827/?token=fixture&redirect=x",
		"http://127.0.0.1:43827/subpath?token=fixture", "http://127.0.0.1:43827/?token=%zz",
	} {
		if parseEntry("dsh web: "+addr) != nil {
			t.Fatalf("accepted %s", addr)
		}
	}
}

func TestReadinessAcceptsSplitLineNotOversizedOutput(t *testing.T) {
	log := diagnostics.New(t.TempDir()).DSH
	r := &childOutput{urls: make(chan *url.URL, 1), record: func(line string) { log.Append("STDOUT", line) }}
	io.WriteString(r, strings.Repeat("q", 9000)+"dsh web: http://127.0.0.1:43827/?token=bad\n")
	io.WriteString(r, "dsh ")
	io.WriteString(r, "web: http://127.0.0.1:43827/?token=good\r\n")
	stderr := &childOutput{record: func(line string) { log.Append("STDERR", line) }}
	io.WriteString(stderr, "final diagnostic")
	stderr.finishLine(false)
	select {
	case u := <-r.urls:
		if u.Query().Get("token") != "good" {
			t.Fatal("incorrect readiness record")
		}
	default:
		t.Fatal("missing readiness record")
	}
	got := log.Recent().Text
	if strings.Contains(got, "token=") || !strings.Contains(got, "DSH Web 已输出启动入口") ||
		!strings.Contains(got, "STDERR  final diagnostic") || !strings.Contains(got, "超过 8 KiB") {
		t.Fatalf("incorrect captured output: %q", got)
	}
}

func TestInstalledEntryChecksPackageAndVersion(t *testing.T) {
	root := t.TempDir()
	write := func(dir, version, binName string) string {
		p := filepath.Join(root, dir, "node_modules", "@deepseek-ai", "dsh")
		if err := os.MkdirAll(filepath.Join(p, "lib"), 0o700); err != nil {
			t.Fatal(err)
		}
		body, err := json.Marshal(map[string]any{"name": packageName, "version": version, "bin": map[string]string{"dsh": binName}})
		if err != nil {
			t.Fatal(err)
		}
		for name, content := range map[string][]byte{"package.json": body, "lib/bin.js": {}} {
			if err := os.WriteFile(filepath.Join(p, filepath.FromSlash(name)), content, 0o600); err != nil {
				t.Fatal(err)
			}
		}
		return p
	}
	selected := write("selected", "2.0.0-alpha.1", "lib/bin.js")
	write("other", "1.0.0", "lib/bin.js")
	write("wrongbin", "2.0.0-alpha.1", "lib/other.js")
	entry, ok := installedEntry(filepath.Join(root, "selected"), "2.0.0-alpha.1")
	if !ok || entry != filepath.Join(selected, "lib", "bin.js") {
		t.Fatalf("unexpected entry %q", entry)
	}
	if _, ok := installedEntry(filepath.Join(root, "other"), "2.0.0-alpha.1"); ok {
		t.Fatal("wrong version accepted")
	}
	if _, ok := installedEntry(filepath.Join(root, "wrongbin"), "2.0.0-alpha.1"); ok {
		t.Fatal("wrong bin accepted")
	}
	if _, ok := installedEntry(filepath.Join(root, "missing"), "2.0.0-alpha.1"); ok {
		t.Fatal("missing package accepted")
	}
}

func TestOwnedShimRecognizesOnlyManagerLinks(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("symlink ownership is covered by .cmd shims on Windows")
	}
	root := t.TempDir()
	t.Setenv("XDG_DATA_HOME", filepath.Join(root, "data"))
	state := filepath.Join(root, "state")
	rt := Runtime{StateDir: state}
	link := func(name, target string) string {
		path := filepath.Join(root, name)
		if err := os.Symlink(target, path); err != nil {
			t.Fatal(err)
		}
		return path
	}
	own := link("own", filepath.Join(root, "data", "dsh", "versions", "1.0.0", "node_modules", "@deepseek-ai", "dsh", "lib", "bin.js"))
	stopgap := link("stopgap", filepath.Join(state, "runtime", "versions", "1.0.0", "node_modules", "@deepseek-ai", "dsh", "lib", "bin.js"))
	legacy := link("legacy", "/Applications/DSH Manager.app/Contents/Helpers/DSHNodeHelper")
	other := link("other", "/usr/local/bin/dsh-real")
	if !rt.ownedShim(own) || !rt.ownedShim(stopgap) || !rt.ownedShim(legacy) {
		t.Fatal("manager-owned links were not recognized")
	}
	if rt.ownedShim(other) {
		t.Fatal("an unrelated dsh link was claimed")
	}
}

func TestMigrateLegacyRuntimeMovesStopgapVersion(t *testing.T) {
	root := t.TempDir()
	t.Setenv("XDG_DATA_HOME", filepath.Join(root, "data"))
	state := filepath.Join(root, "state")
	rt := Runtime{StateDir: state}
	const version = "2.0.0-alpha.1"
	legacy := filepath.Join(state, "runtime", "versions", version)
	pkgRoot := filepath.Join(legacy, "node_modules", "@deepseek-ai", "dsh")
	if err := os.MkdirAll(filepath.Join(pkgRoot, "lib"), 0o700); err != nil {
		t.Fatal(err)
	}
	body, err := json.Marshal(map[string]any{"name": packageName, "version": version, "bin": map[string]string{"dsh": "lib/bin.js"}})
	if err != nil {
		t.Fatal(err)
	}
	for name, content := range map[string][]byte{"package.json": body, "lib/bin.js": {}} {
		if err := os.WriteFile(filepath.Join(pkgRoot, filepath.FromSlash(name)), content, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	target := filepath.Join(root, "data", "dsh", "versions", version)
	if err := rt.migrateLegacyRuntime(version, target); err != nil {
		t.Fatal(err)
	}
	if _, ok := installedEntry(target, version); !ok {
		t.Fatal("migrated version is not usable")
	}
	if _, err := os.Stat(legacy); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("legacy version still exists: %v", err)
	}
}

func TestWriteShimReplacesManagerLink(t *testing.T) {
	root := t.TempDir()
	path := filepath.Join(root, ".local", "bin", shimName())
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		t.Fatal(err)
	}
	if runtime.GOOS == "windows" {
		if err := os.WriteFile(path, []byte("@echo off\r\nrem "+shimMarker+"\r\nold\r\n"), 0o700); err != nil {
			t.Fatal(err)
		}
	} else if err := os.Symlink("/old/entry.js", path); err != nil {
		t.Fatal(err)
	}
	entry := "/new runtime/node_modules/@deepseek-ai/dsh/lib/bin.js"
	if err := writeShim(path, "/usr/local/bin/node", entry); err != nil {
		t.Fatal(err)
	}
	if runtime.GOOS == "windows" {
		data, err := os.ReadFile(path)
		if err != nil || !strings.Contains(string(data), shimMarker) || !strings.Contains(string(data), entry) {
			t.Fatalf("unexpected shim: %q (%v)", data, err)
		}
		return
	}
	target, err := os.Readlink(path)
	if err != nil || target != entry {
		t.Fatalf("unexpected shim target %q: %v", target, err)
	}
}

func TestNpmDiagnosticCaptureIsBounded(t *testing.T) {
	out := &boundedOutput{max: 8}
	if _, err := io.Copy(out, strings.NewReader(strings.Repeat("s", 1000))); err != nil || out.String() != "ssssssss" || !out.overflow {
		t.Fatalf("length=%d overflow=%v err=%v", len(out.String()), out.overflow, err)
	}
}

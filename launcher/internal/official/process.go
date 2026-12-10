package official

import (
	"bytes"
	"context"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os/exec"
	"strings"
	"sync"
	"time"

	"github.com/kiva-9/dsh-manager/launcher/internal/launch"
)

const listenHost = "127.0.0.1"
const listenPort = "43827"

// A private pipe translates Stop and parent exit to the official CLI's SIGINT
// handler. In particular, Process.Signal(os.Interrupt) isn't implemented on
// Windows and TerminateProcess would skip DSH's task and data shutdown.
// DSH plugins can copy process.execArgv when launching other CLI commands.
// Consume the opt-in before the Web entry runs so those children ignore it.
const stopBridgeEnv = "DSH_MANAGER_STOP_ON_STDIN"
const stopBridge = `
const key = '` + stopBridgeEnv + `';
if (process.env[key] === '1') {
  delete process.env[key];
  const input = process.stdin;
  let data = '', stopped = false;
  function stop() {
    if (stopped) return;
    stopped = true;
    input.pause();
    if (process.listenerCount('SIGINT')) process.emit('SIGINT');
    else process.exit(130);
  }
  input.setEncoding('utf8');
  input.on('data', text => {
    data += text;
    if (data === 'stop\n') stop();
    else if (!'stop\n'.startsWith(data)) stop();
  });
  input.on('end', stop);
  input.on('error', stop);
  input.unref?.();
}
`

var stopBridgeImport = "--import=data:text/javascript;base64," + base64.StdEncoding.EncodeToString([]byte(stopBridge))

func (r Runtime) Start(ctx context.Context, pkg launch.Package) (launch.Process, error) {
	if err := assertPortFree(); err != nil {
		return nil, err
	}
	// Do not use CommandContext: the deadline belongs to startup verification,
	// not the lifetime of the service that was successfully started.
	cmd := exec.Command(pkg.Node, stopBridgeImport, pkg.Entry, "web", "--host", listenHost, "--port", listenPort, "--no-open")
	cmd.Dir, cmd.Env = r.Workspace, append(toolEnv(pkg.Node), stopBridgeEnv+"=1")
	cmd.WaitDelay = time.Second
	hideWindow(cmd)
	input, err := cmd.StdinPipe()
	if err != nil {
		return nil, errors.New("无法建立本地停止通道")
	}
	stdout := &childOutput{urls: make(chan *url.URL, 1), record: func(line string) { r.Log.Append("STDOUT", line) }}
	stderr := &childOutput{record: func(line string) { r.Log.Append("STDERR", line) }}
	cmd.Stdout, cmd.Stderr = stdout, stderr
	if err := cmd.Start(); err != nil {
		input.Close()
		return nil, errors.New("无法启动官方 DSH CLI，请检查 Node.js 安装")
	}
	p := &webProcess{cmd: cmd, input: input, done: make(chan struct{}), openURL: r.OpenURL}
	go func() {
		err := cmd.Wait()
		stdout.finishLine(false)
		stderr.finishLine(false)
		if err != nil {
			r.Log.Append("PROCESS", "DSH Web 进程已退出："+err.Error())
		} else {
			r.Log.Append("PROCESS", "DSH Web 进程已退出")
		}
		close(p.done)
	}()
	select {
	case <-p.done:
		if err := assertPortFree(); err != nil {
			return nil, err
		}
		return nil, errors.New("DSH 在就绪前退出；请用官方 CLI 检查 Web Profile 的启动诊断")
	case u := <-stdout.urls:
		if err := verifyWeb(ctx, u); err != nil {
			return p.failStart(err)
		}
		if !p.Alive() {
			return nil, errors.New("DSH 在就绪检查后退出")
		}
		p.entry = u
		// The web is ready, so make the terminal dsh command resolve to the same
		// program the manager just started. A publication conflict is reported
		// but never stops a working web service.
		if shim, err := r.Publish(pkg.Node, pkg.Entry); err != nil {
			r.Log.Append("ERROR", "无法同步 dsh 命令："+err.Error())
		} else {
			r.Log.Append("INFO", "dsh 命令已指向 DSH "+pkg.Version+"："+shim)
			r.pruneVersions(pkg.Version)
		}
		return p, nil
	case <-ctx.Done():
		return p.failStart(errors.New("DSH 未在固定地址发布就绪入口；请检查官方 Web Profile 的启动诊断和对外 URL 设置"))
	}
}

func assertPortFree() error {
	listener, err := net.Listen("tcp4", net.JoinHostPort(listenHost, listenPort))
	if err != nil {
		return errors.New("固定端口 43827 无法绑定；请检查占用或系统端口限制，启动器不会结束其他进程或更换端口")
	}
	return listener.Close()
}

type webProcess struct {
	cmd         *exec.Cmd
	input       io.WriteCloser
	done        chan struct{}
	entry       *url.URL
	openURL     func(string) error
	requestStop sync.Once
}

func (p *webProcess) Alive() bool {
	select {
	case <-p.done:
		return false
	default:
		return true
	}
}

func (p *webProcess) Open() error {
	if !p.Alive() {
		return errors.New("DSH Web 已退出，请重新启动")
	}
	if p.entry == nil {
		return errors.New("DSH Web 尚未就绪，请先停止此进程")
	}
	if p.openURL == nil {
		return errors.New("未配置系统浏览器打开方式")
	}
	if err := p.openURL(p.entry.String()); err != nil {
		return errors.New("DSH Web 已运行，但系统未能打开默认浏览器")
	}
	return nil
}

func (p *webProcess) Stop(ctx context.Context) error {
	if !p.Alive() {
		return nil
	}
	p.requestStop.Do(func() { _, _ = io.WriteString(p.input, "stop\n"); _ = p.input.Close() })
	select {
	case <-p.done:
		return nil
	case <-ctx.Done():
		return errors.New("DSH 尚未退出；未强制结束进程，也未切换版本")
	}
}

func (p *webProcess) failStart(reason error) (launch.Process, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 6*time.Second)
	defer cancel()
	if p.Stop(ctx) == nil {
		return nil, reason
	}
	// This Web never passed readiness and was not opened to the user. Kill
	// only the exact child we created rather than finding another PID by port.
	_ = p.cmd.Process.Kill()
	select {
	case <-p.done:
		return nil, reason
	case <-time.After(2 * time.Second):
		return p, fmt.Errorf("%w。失败的进程尚未确认退出，请先停止 DSH Web", reason)
	}
}

type childOutput struct {
	line    []byte
	discard bool
	urls    chan *url.URL
	record  func(string)
}

func (r *childOutput) Write(p []byte) (int, error) {
	n := len(p)
	for len(p) > 0 {
		i := bytes.IndexByte(p, '\n')
		part := p
		if i >= 0 {
			part = p[:i]
		}
		if len(r.line)+len(part) > 8192 {
			r.discard = true
		}
		if !r.discard {
			r.line = append(r.line, part...)
		}
		if i < 0 {
			break
		}
		r.finishLine(true)
		r.line = r.line[:0]
		r.discard = false
		p = p[i+1:]
	}
	return n, nil
}

func (r *childOutput) finishLine(complete bool) {
	if r.discard {
		if r.record != nil {
			r.record("输出行超过 8 KiB，已省略")
		}
		return
	}
	line := string(r.line)
	if r.record != nil && line != "" {
		r.record(line)
	}
	// Only complete lines on stdout may signal that the service is ready.
	if complete && r.urls != nil {
		if u := parseEntry(line); u != nil {
			select {
			case r.urls <- u:
			default:
			}
		}
	}
}

func parseEntry(line string) *url.URL {
	s, ok := strings.CutPrefix(strings.TrimSpace(line), "dsh web:")
	if !ok {
		return nil
	}
	u, err := url.Parse(strings.TrimSpace(s))
	if err != nil || u.Scheme != "http" || u.Host != listenHost+":"+listenPort || u.User != nil || u.Fragment != "" || u.Opaque != "" || u.EscapedPath() != "" && u.EscapedPath() != "/" {
		return nil
	}
	if u.RawQuery != "" {
		q, err := url.ParseQuery(u.RawQuery)
		if err != nil || len(q) != 1 || len(q["token"]) != 1 || len(q["token"][0]) == 0 || len(q["token"][0]) > 4096 {
			return nil
		}
	}
	u.Path = "/"
	return u
}

func verifyWeb(ctx context.Context, entry *url.URL) error {
	// No proxy, no external redirects, and never include the signed URL in
	// diagnostic text. The authenticator is DSH, not the launcher.
	transport := &http.Transport{DialContext: (&net.Dialer{Timeout: 2 * time.Second}).DialContext}
	defer transport.CloseIdleConnections()
	client := &http.Client{Transport: transport, CheckRedirect: noRedirect, Timeout: 4 * time.Second}
	fetch := func(target string, cookies []*http.Cookie) (*http.Response, error) {
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, target, nil)
		if err != nil {
			return nil, err
		}
		req.Header.Set("Accept", "text/html")
		for _, c := range cookies {
			req.AddCookie(c)
		}
		return client.Do(req)
	}
	res, err := fetch(entry.String(), nil)
	if err != nil {
		return errors.New("固定地址未通过 DSH Web 就绪检查")
	}
	res.Body.Close()
	if entry.RawQuery == "" {
		if res.StatusCode == http.StatusOK || res.StatusCode == http.StatusUnauthorized || res.StatusCode == http.StatusForbidden {
			return nil
		}
		return fmt.Errorf("官方 Web 入口返回 HTTP %d", res.StatusCode)
	}
	redirect, locErr := res.Location()
	cookies := res.Cookies()
	if locErr != nil || redirect.String() != launch.Address || res.StatusCode != http.StatusSeeOther || len(cookies) == 0 {
		return errors.New("官方 Web 登录入口未返回预期的本地会话")
	}
	page, err := fetch(launch.Address, cookies)
	if err != nil {
		return errors.New("未能读取登录后的官方 Web 页面")
	}
	page.Body.Close()
	if page.StatusCode != http.StatusOK || !strings.HasPrefix(page.Header.Get("Content-Type"), "text/html") {
		return fmt.Errorf("登录后的官方 Web 页面返回 HTTP %d", page.StatusCode)
	}
	return nil
}

package diagnostics

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf8"
)

const (
	TailBytes       = 64 << 10
	maxSegmentBytes = 512 << 10
	maxMessageBytes = 8 << 10
)

type Logs struct{ DSH, Manager *Log }

func New(directory string) *Logs {
	return &Logs{
		DSH:     &Log{path: filepath.Join(directory, "dsh.log")},
		Manager: &Log{path: filepath.Join(directory, "manager.log")},
	}
}

// Log keeps a current segment and one previous segment. The two sources are
// independent and remain readable while a service or launcher update is busy.
type Log struct {
	mu       sync.Mutex
	path     string
	writeErr error
}

type Tail struct{ Text, Error string }

func (l *Log) Append(level, message string) {
	if l == nil {
		return
	}
	message = redact(message)
	if message == "" {
		return
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	line := fmt.Sprintf("%s  %-7s %s\n", time.Now().Format("2006-01-02 15:04:05"), level, message)
	l.writeErr = l.appendLine(line)
}

func (l *Log) appendLine(line string) error {
	if err := os.MkdirAll(filepath.Dir(l.path), 0o700); err != nil {
		return err
	}
	info, err := logInfo(l.path)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	if info != nil && info.Size()+int64(len(line)) > maxSegmentBytes {
		if err := os.Rename(l.path, l.path+".1"); err != nil {
			return err
		}
	}
	f, err := os.OpenFile(l.path, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		return err
	}
	_, err = io.WriteString(f, line)
	return errors.Join(err, f.Close())
}

func (l *Log) Recent() Tail {
	if l == nil {
		return Tail{}
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	latest, clipped, err := readTail(l.path, TailBytes)
	if err != nil {
		return Tail{Error: "无法读取日志：" + err.Error()}
	}
	result := Tail{Text: string(latest)}
	if !clipped {
		previous, _, err := readTail(l.path+".1", TailBytes-len(latest))
		if err != nil {
			result.Error = "无法读取较早的日志：" + err.Error()
			return result
		}
		result.Text = string(previous) + result.Text
	}
	if l.writeErr != nil {
		result.Error = "日志写入失败：" + l.writeErr.Error()
	}
	return result
}

func logInfo(path string) (os.FileInfo, error) {
	info, err := os.Lstat(path)
	if err == nil && !info.Mode().IsRegular() {
		return nil, errors.New("日志路径不是普通文件")
	}
	return info, err
}

func readTail(path string, limit int) ([]byte, bool, error) {
	if limit <= 0 {
		return nil, false, nil
	}
	info, err := logInfo(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil, false, nil
	}
	if err != nil {
		return nil, false, err
	}
	f, err := os.Open(path)
	if err != nil {
		return nil, false, err
	}
	defer f.Close()
	start := info.Size() - int64(limit)
	if start <= 0 {
		data, err := io.ReadAll(io.LimitReader(f, int64(limit)))
		return data, false, err
	}
	// Read the preceding byte as well so a complete line at the boundary is kept.
	if _, err := f.Seek(start-1, io.SeekStart); err != nil {
		return nil, false, err
	}
	data, err := io.ReadAll(io.LimitReader(f, int64(limit)+1))
	_, tail, _ := bytes.Cut(data, []byte{'\n'})
	return tail, true, err
}

var (
	ansiEscape  = regexp.MustCompile(`\x1b(?:\[[0-?]*[ -/]*[@-~]|\][^\x07\x1b]*(?:\x07|\x1b\\))`)
	authHeader  = regexp.MustCompile(`(?i)((?:authorization|proxy-authorization|set-cookie|cookie)\b["']?\s*[:=]\s*).+`)
	readyLine   = regexp.MustCompile(`(?i)dsh web:`)
	secretValue = regexp.MustCompile(`(?i)((?:[a-z0-9_-]*(?:token|api[_-]?key|password|secret))\b["']?\s*[:=]\s*)(?:"[^"]*"|'[^']*'|[^&\s"',;)}]+)`)
)

func redact(message string) string {
	message = ansiEscape.ReplaceAllString(message, "")
	message = strings.Map(func(r rune) rune {
		if unicode.IsSpace(r) && r != ' ' {
			return ' '
		}
		if unicode.IsControl(r) {
			return -1
		}
		return r
	}, message)
	// The official ready line can contain a one-time browser login token. Only
	// readiness consumes that URL. The log records that the entry was emitted.
	if match := readyLine.FindStringIndex(message); match != nil {
		message = message[:match[0]] + "DSH Web 已输出启动入口"
	}
	message = authHeader.ReplaceAllString(message, "${1}[已隐藏]")
	message = secretValue.ReplaceAllString(message, "${1}[已隐藏]")
	message = strings.TrimSpace(message)
	if len(message) > maxMessageBytes {
		end := maxMessageBytes
		for !utf8.RuneStart(message[end]) {
			end--
		}
		message = message[:end] + "…"
	}
	return message
}

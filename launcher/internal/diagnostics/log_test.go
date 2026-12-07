package diagnostics

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestLogsRemainSeparateAndRedactedAfterReopen(t *testing.T) {
	directory := filepath.Join(t.TempDir(), "logs")
	logs := New(directory)
	logs.DSH.Append("STDOUT", "\x1b[32mListening\x1b[0m at http://127.0.0.1/?access_token=fixture-one")
	logs.DSH.Append("STDERR", `"Authorization": "Bearer fixture-two"`)
	logs.Manager.Append("INFO", "检查启动器更新完成")
	reopened := New(directory)
	dsh, manager := reopened.DSH.Recent(), reopened.Manager.Recent()
	if dsh.Error != "" || manager.Error != "" || strings.Contains(dsh.Text, "fixture-") ||
		strings.Contains(dsh.Text, "\x1b") || !strings.Contains(dsh.Text, "Listening") ||
		strings.Count(dsh.Text, "[已隐藏]") != 2 || strings.Contains(dsh.Text, "启动器更新") ||
		strings.Contains(manager.Text, "Listening") || !strings.Contains(manager.Text, "启动器更新") {
		t.Fatalf("unexpected log tails: %#v, %#v", dsh, manager)
	}
}

func TestLogRotationAndBoundedTail(t *testing.T) {
	log := New(t.TempDir()).DSH
	earlier := strings.Repeat("earlier line\n", maxSegmentBytes/len("earlier line\n"))
	if err := os.WriteFile(log.path, []byte(earlier), 0o600); err != nil {
		t.Fatal(err)
	}
	log.Append("STDOUT", "rotation starts here")
	if tail := log.Recent(); tail.Error != "" || len(tail.Text) > TailBytes ||
		!strings.HasPrefix(tail.Text, "earlier line\n") || !strings.Contains(tail.Text, "rotation starts here") {
		t.Fatal("rotation did not preserve a bounded chronological tail")
	}
	recent := strings.Repeat("recent line\n", TailBytes/len("recent line\n")+2)
	if err := os.WriteFile(log.path, []byte(recent), 0o600); err != nil {
		t.Fatal(err)
	}
	if tail := log.Recent(); tail.Error != "" || len(tail.Text) > TailBytes || strings.Contains(tail.Text, "earlier") ||
		!strings.HasPrefix(tail.Text, "recent line\n") {
		t.Fatal("a clipped tail included an older segment or a partial line")
	}
}

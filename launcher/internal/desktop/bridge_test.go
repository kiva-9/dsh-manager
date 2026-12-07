package desktop

import (
	"errors"
	"strconv"
	"testing"

	"github.com/kiva-9/dsh-manager/launcher/internal/launch"
)

type testController struct {
	state     launch.Snapshot
	calls     []string
	stopError error
}

func (c *testController) Snapshot() launch.Snapshot       { return c.state }
func (c *testController) record(call string) error        { c.calls = append(c.calls, call); return nil }
func (c *testController) Primary() error                  { return c.record("primary") }
func (c *testController) Restart() error                  { return c.record("restart") }
func (c *testController) RetrySave(version string) error  { return c.record("retrySave:" + version) }
func (c *testController) Stop() error                     { _ = c.record("stop"); return c.stopError }
func (c *testController) Check() error                    { return c.record("check") }
func (c *testController) Apply() error                    { return c.record("apply") }
func (c *testController) SetChannel(channel string) error { return c.record("channel:" + channel) }
func (c *testController) SetHistoryLimit(limit int) error {
	return c.record("historyLimit:" + strconv.Itoa(limit))
}
func (c *testController) Rollback(version string) error { return c.record("rollback:" + version) }

func TestRejectsStaleTargetsAndRoutesBothViewsToSameController(t *testing.T) {
	c := &testController{state: launch.Snapshot{Running: true, Active: "1.0.0", Candidate: "1.1.0", History: []string{"0.9.0"}}}
	b := &Bridge{controller: c}
	for _, call := range [][3]string{{"stop", "", "0.9.0"}, {"apply", "1.2.0", "1.0.0"}, {"rollback", "0.8.0", "1.0.0"}} {
		if err := b.Dispatch(call[0], call[1], call[2]); err == nil {
			t.Fatalf("accepted stale call %v", call)
		}
	}
	if len(c.calls) != 0 {
		t.Fatalf("stale calls touched controller: %v", c.calls)
	}
	if err := b.Dispatch("apply", "1.1.0", "1.0.0"); err != nil {
		t.Fatal(err)
	}
	if err := b.Dispatch("rollback", "0.9.0", "1.0.0"); err != nil {
		t.Fatal(err)
	}
	if len(c.calls) != 2 || c.calls[0] != "apply" || c.calls[1] != "rollback:0.9.0" {
		t.Fatalf("calls %v", c.calls)
	}
}

func TestWindowActionsAndCleanAddressStayAvailableDuringOperation(t *testing.T) {
	var shown, hidden int
	var copied string
	c := &testController{state: launch.Snapshot{Busy: true, Address: "unexpected-data"}}
	b := &Bridge{controller: c, showMain: func() { shown++ }, hideTray: func() { hidden++ }, copyText: func(s string) bool { copied = s; return true }}
	for _, action := range []string{"showMain", "hideTray", "copyAddress"} {
		if err := b.Dispatch(action, "not address data", ""); err != nil {
			t.Fatal(err)
		}
	}
	if shown != 1 || hidden != 1 || copied != launch.Address {
		t.Fatalf("wrong UI outcome %d %d %q", shown, hidden, copied)
	}
	if err := b.Dispatch("check", "", ""); !errors.Is(err, launch.ErrBusy) {
		t.Fatalf("busy = %v", err)
	}
}

func TestRetrySaveUsesTheDisplayedPendingVersion(t *testing.T) {
	c := &testController{state: launch.Snapshot{PendingSave: "1.1.0"}}
	b := &Bridge{controller: c}
	if err := b.Dispatch("retrySave", "1.2.0", ""); err == nil || len(c.calls) != 0 {
		t.Fatalf("accepted a stale retry: %v, %v", err, c.calls)
	}
	if err := b.Dispatch("retrySave", "1.1.0", ""); err != nil || len(c.calls) != 1 || c.calls[0] != "retrySave:1.1.0" {
		t.Fatalf("retry did not reach the controller: %v, %v", err, c.calls)
	}
}

func TestQuitDoesNotDiscardAnOwnedServiceOnStopFailure(t *testing.T) {
	c := &testController{state: launch.Snapshot{Running: true, Active: "1.0.0"}, stopError: errors.New("not stopped")}
	quit := false
	b := &Bridge{controller: c, quit: func() { quit = true }}
	if err := b.Dispatch("quit", "", "1.0.0"); !errors.Is(err, c.stopError) || quit {
		t.Fatalf("quit=%v err=%v", quit, err)
	}
	c.stopError = nil
	if err := b.Dispatch("quit", "", "1.0.0"); err != nil || !quit {
		t.Fatalf("quit=%v err=%v", quit, err)
	}
}

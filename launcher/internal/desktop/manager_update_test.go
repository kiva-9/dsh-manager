package desktop

import (
	"errors"
	"testing"

	"github.com/kiva-9/dsh-manager/launcher/internal/appupdate"
	"github.com/kiva-9/dsh-manager/launcher/internal/launch"
)

type updateStub struct {
	called bool
	fail   error
}

func (*updateStub) Status() appupdate.Status { return appupdate.Status{Enabled: true} }
func (*updateStub) Check() error             { return nil }
func (*updateStub) Download(string) error    { return nil }
func (u *updateStub) Restart(_ string, before func() error) error {
	if err := before(); err != nil {
		return err
	}
	u.called = true
	return u.fail
}

func TestManagerUpdateCannotRestartWithoutConfirmingDSHStop(t *testing.T) {
	c := &testController{state: launch.Snapshot{Running: true, Active: "1.0.0"}, stopError: errors.New("not stopped")}
	u := &updateStub{}
	b := &Bridge{controller: c, manager: u}
	if err := b.ManagerAction("restart", "v2.0.0", "0.9.0"); err == nil || len(c.calls) != 0 {
		t.Fatalf("stale state err=%v calls=%v", err, c.calls)
	}
	if err := b.ManagerAction("restart", "v2.0.0", "1.0.0"); !errors.Is(err, c.stopError) || u.called || b.closing {
		t.Fatalf("stop check err=%v applied=%v closing=%v", err, u.called, b.closing)
	}
	c.stopError = nil
	var allowed bool
	b.allowUpdateExit = func(enabled bool) { allowed = enabled }
	u.fail = errors.New("helper failed")
	if err := b.ManagerAction("restart", "v2.0.0", "1.0.0"); !errors.Is(err, u.fail) || !u.called || allowed || b.closing {
		t.Fatalf("failed restart err=%v allowed=%v closing=%v", err, allowed, b.closing)
	}
}

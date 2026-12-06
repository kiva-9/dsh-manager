package appupdate

import (
	"context"
	"errors"
	"testing"

	"github.com/wailsapp/wails/v3/pkg/updater"
)

type fakeEngine struct {
	release                     *updater.Release
	checks, downloads, restarts int
	err                         error
}

func (f *fakeEngine) Check(context.Context) (*updater.Release, error) {
	f.checks++
	return f.release, f.err
}
func (f *fakeEngine) DownloadAndInstall(context.Context) error { f.downloads++; return nil }
func (f *fakeEngine) Restart(context.Context) error            { f.restarts++; return f.err }
func (f *fakeEngine) DownloadedPath() string                   { return "" }

func offer(v string) *updater.Release {
	return &updater.Release{Version: v, Artifact: updater.Artifact{Filename: WindowsAsset},
		Verification: &updater.Verification{DigestAlgo: "sha256", Digest: []byte{1}, SignatureAlgo: "ed25519", Signature: []byte{2}}}
}

func TestDownloadAndRestartAreSeparateWithRevalidation(t *testing.T) {
	f := &fakeEngine{release: offer("v1.0.1")}
	m := &Manager{engine: f, status: Status{Enabled: true}}
	if err := m.Check(); err != nil {
		t.Fatal(err)
	}
	if f.downloads != 0 || m.Status().Ready {
		t.Fatal("checking installed or downloaded")
	}
	if err := m.Download("v1.0.1"); err != nil {
		t.Fatal(err)
	}
	if !m.Status().Ready || f.downloads != 1 || f.restarts != 0 {
		t.Fatalf("download state %+v", m.Status())
	}
	stopErr := errors.New("DSH stop not confirmed")
	if err := m.Restart("v1.0.1", func() error { return stopErr }); !errors.Is(err, stopErr) || f.restarts != 0 || !m.Status().Ready {
		t.Fatalf("restart with active DSH: %v %+v", err, m.Status())
	}
	if err := m.Restart("v1.0.1", func() error { return nil }); err != nil || f.restarts != 1 || f.checks != 4 {
		t.Fatalf("verified restart err=%v engine=%+v", err, f)
	}
}

func TestWithdrawnOrReplacedReleaseCannotBeInstalled(t *testing.T) {
	for _, tc := range []struct {
		name    string
		updated *updater.Release
	}{{"withdrawn", nil}, {"different tag", offer("v1.0.2")}, {"different bytes", offer("v1.0.1")}} {
		t.Run(tc.name, func(t *testing.T) {
			f := &fakeEngine{release: offer("v1.0.1")}
			m := &Manager{engine: f, status: Status{Enabled: true}}
			if err := m.Check(); err != nil {
				t.Fatal(err)
			}
			if err := m.Download("v1.0.1"); err != nil {
				t.Fatal(err)
			}
			if tc.name == "different bytes" {
				tc.updated.Verification.Digest[0] = 3
			}
			f.release = tc.updated
			if err := m.Restart("v1.0.1", func() error { t.Fatal("stopping DSH after invalid update"); return nil }); err == nil {
				t.Fatal("stale package was allowed")
			}
			if f.restarts != 0 || m.Status().Ready || m.Status().Candidate != "" {
				t.Fatalf("stale package still staged: %+v", m.Status())
			}
		})
	}
}

package launch

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"
)

const (
	oldVersion = "0.2.2-rc.5"
	newVersion = "0.2.3-alpha.4"
)

type fakeRuntime struct {
	log                 []string
	resolve             string
	prepareErr, stopErr error
	beforePrepare       func()
	start               func(Package) (Process, error)
}

type fakeProcess struct {
	runtime *fakeRuntime
	live    bool
}

func (r *fakeRuntime) Resolve(_ context.Context, channel string) (string, error) {
	r.log = append(r.log, "resolve "+channel)
	return r.resolve, nil
}
func (r *fakeRuntime) Prepare(_ context.Context, version string) (Package, error) {
	r.log = append(r.log, "prepare "+version)
	if r.beforePrepare != nil {
		r.beforePrepare()
	}
	return Package{Version: version, Node: "fixture-node", Entry: filepath.Join("packages", version, "bin.js")}, r.prepareErr
}
func (r *fakeRuntime) Start(_ context.Context, pkg Package) (Process, error) {
	r.log = append(r.log, "start "+pkg.Version)
	if r.start != nil {
		return r.start(pkg)
	}
	return &fakeProcess{r, true}, nil
}
func (p *fakeProcess) Alive() bool { return p.live }
func (p *fakeProcess) Open() error { p.runtime.log = append(p.runtime.log, "open"); return nil }
func (p *fakeProcess) Stop(context.Context) error {
	p.runtime.log = append(p.runtime.log, "stop")
	if p.runtime.stopErr != nil {
		return p.runtime.stopErr
	}
	p.live = false
	return nil
}

type memoryStore struct {
	selected Selection
	err      error
}

func (s *memoryStore) Save(v Selection) error {
	if s.err != nil {
		return s.err
	}
	s.selected = v
	return nil
}

func TestLaunchRestartUpdateRollback(t *testing.T) {
	r := &fakeRuntime{resolve: oldVersion}
	s := &memoryStore{}
	c := New(r, s, Selection{Channel: "latest"}, nil)
	if err := c.Primary(); err != nil {
		t.Fatal(err)
	}
	if s.selected.Version != oldVersion || !c.Snapshot().Running {
		t.Fatalf("first launch: %#v", c.Snapshot())
	}
	if err := c.Restart(); err != nil {
		t.Fatal(err)
	}
	r.resolve = newVersion
	if err := c.Check(); err != nil {
		t.Fatal(err)
	}
	if err := c.Apply(); err != nil {
		t.Fatal(err)
	}
	if s.selected.Version != newVersion || !slices.Equal(s.selected.History, []string{oldVersion}) {
		t.Fatalf("updated: %#v", s.selected)
	}
	if err := c.Rollback(oldVersion); err != nil {
		t.Fatal(err)
	}
	if s.selected.Version != oldVersion || !slices.Equal(s.selected.History, []string{newVersion}) {
		t.Fatalf("rolled back: %#v", s.selected)
	}
	want := []string{"resolve latest", "prepare " + oldVersion, "start " + oldVersion, "open",
		"prepare " + oldVersion, "stop", "start " + oldVersion,
		"resolve latest", "prepare " + newVersion, "stop", "start " + newVersion,
		"prepare " + oldVersion, "stop", "start " + oldVersion}
	if !slices.Equal(r.log, want) {
		t.Fatalf("commands:\n%q\nwant:\n%q", r.log, want)
	}
}

func TestFailedPreparationAndStopLeaveRunningVersion(t *testing.T) {
	for _, kind := range []string{"prepare", "stop"} {
		t.Run(kind, func(t *testing.T) {
			r := &fakeRuntime{resolve: newVersion}
			c := New(r, &memoryStore{}, Selection{Channel: "latest", Version: oldVersion}, nil)
			if err := c.Primary(); err != nil {
				t.Fatal(err)
			}
			if err := c.Check(); err != nil {
				t.Fatal(err)
			}
			r.log = nil
			fixture := errors.New("fixture failure")
			if kind == "prepare" {
				r.prepareErr = fixture
			} else {
				r.stopErr = fixture
			}
			if err := c.Apply(); !errors.Is(err, fixture) {
				t.Fatalf("got %v", err)
			}
			if v := c.Snapshot(); !v.Running || v.Active != oldVersion || v.Selected != oldVersion || v.Candidate != newVersion {
				t.Fatalf("lost running service: %#v", v)
			}
			want := []string{"prepare " + newVersion}
			if kind == "stop" {
				want = append(want, "stop")
			}
			if !slices.Equal(r.log, want) {
				t.Fatalf("commands %q want %q", r.log, want)
			}
		})
	}
}

func TestFailedSwitchRestoresPriorRunningPackage(t *testing.T) {
	for _, action := range []string{"update", "rollback"} {
		t.Run(action, func(t *testing.T) {
			r := &fakeRuntime{resolve: newVersion}
			old := Selection{Channel: "alpha", Version: oldVersion, History: []string{newVersion}}
			s := &memoryStore{selected: old}
			c := New(r, s, old, nil)
			if err := c.Primary(); err != nil {
				t.Fatal(err)
			}
			running := c.active
			if err := c.Check(); err != nil {
				t.Fatal(err)
			}
			targetErr := errors.New("fixture startup failure")
			r.start = func(pkg Package) (Process, error) {
				if pkg.Version == newVersion {
					return nil, targetErr
				}
				if pkg != running {
					t.Fatalf("recovery did not reuse the running package: %+v, want %+v", pkg, running)
				}
				return &fakeProcess{r, true}, nil
			}
			r.log = nil
			var err error
			if action == "update" {
				err = c.Apply()
			} else {
				err = c.Rollback(newVersion)
			}
			v := c.Snapshot()
			if !errors.Is(err, targetErr) || !v.Running || v.Active != oldVersion ||
				!strings.Contains(v.Detail, "已恢复运行版本 "+oldVersion) || !reflect.DeepEqual(s.selected, old) {
				t.Fatalf("err=%v snapshot=%+v saved=%+v", err, v, s.selected)
			}
			want := []string{"prepare " + newVersion, "stop", "start " + newVersion, "start " + oldVersion}
			if !slices.Equal(r.log, want) {
				t.Fatalf("commands %q want %q", r.log, want)
			}
		})
	}
}

func TestFailedTargetAndRecoveryKeepPriorSelection(t *testing.T) {
	r := &fakeRuntime{resolve: newVersion}
	old := Selection{Channel: "alpha", Version: oldVersion}
	s := &memoryStore{selected: old}
	c := New(r, s, old, nil)
	if err := c.Primary(); err != nil {
		t.Fatal(err)
	}
	if err := c.Check(); err != nil {
		t.Fatal(err)
	}
	startErr := errors.New("fixture startup failure")
	recoveryErr := errors.New("fixture recovery failure")
	r.start = func(pkg Package) (Process, error) {
		if pkg.Version == newVersion {
			return nil, startErr
		}
		return nil, recoveryErr
	}
	if err := c.Apply(); !errors.Is(err, startErr) || !errors.Is(err, recoveryErr) {
		t.Fatalf("got %v", err)
	}
	if !reflect.DeepEqual(s.selected, old) || c.Snapshot().Running {
		t.Fatalf("unexpected state: %#v", c.Snapshot())
	}
}

func TestFailedTargetStillExitingRemainsOwned(t *testing.T) {
	r := &fakeRuntime{resolve: newVersion}
	c := New(r, &memoryStore{}, Selection{Channel: "latest", Version: oldVersion}, nil)
	if err := c.Primary(); err != nil {
		t.Fatal(err)
	}
	if err := c.Check(); err != nil {
		t.Fatal(err)
	}
	failed := &fakeProcess{r, true}
	r.start = func(pkg Package) (Process, error) {
		if pkg.Version != newVersion {
			t.Fatal("started recovery while the target was still running")
		}
		return failed, errors.New("fixture target still exiting")
	}
	if err := c.Apply(); err == nil {
		t.Fatal("start should have failed")
	}
	if v := c.Snapshot(); !v.Running || v.Active != "" || v.Selected != oldVersion {
		t.Fatalf("unexpected pending exit state: %+v", v)
	}
	if err := c.Stop(); err != nil || failed.Alive() {
		t.Fatalf("target was not stopped: %v", err)
	}
}

func TestFailedVersionSaveCanBeRetriedWithoutRestart(t *testing.T) {
	r := &fakeRuntime{resolve: newVersion}
	old := Selection{Channel: "alpha", Version: oldVersion}
	s := &memoryStore{selected: old}
	c := New(r, s, old, nil)
	if err := c.Primary(); err != nil {
		t.Fatal(err)
	}
	if err := c.Check(); err != nil {
		t.Fatal(err)
	}
	writeErr := errors.New("fixture write failure")
	s.err = writeErr
	if err := c.Apply(); !errors.Is(err, writeErr) {
		t.Fatalf("Apply: %v", err)
	}
	if err := c.Check(); err != nil {
		t.Fatal(err)
	}
	if v := c.Snapshot(); !v.Running || v.Active != newVersion || v.Selected != oldVersion || v.PendingSave != newVersion || s.selected.Version != oldVersion {
		t.Fatalf("pending save was lost: %+v, saved=%+v", v, s.selected)
	}
	if err := c.RetrySave(oldVersion); err == nil {
		t.Fatal("accepted a retry for the wrong version")
	}
	r.log = nil
	s.err = nil
	if err := c.RetrySave(newVersion); err != nil {
		t.Fatal(err)
	}
	if v := c.Snapshot(); v.PendingSave != "" || v.Active != newVersion || v.Selected != newVersion ||
		!slices.Equal(v.History, []string{oldVersion}) || s.selected.Version != newVersion || len(r.log) != 0 {
		t.Fatalf("retry changed the running process or lost history: %+v, saved=%+v, commands=%q", v, s.selected, r.log)
	}
}

func TestRestartAfterFirstVersionSaveFails(t *testing.T) {
	r := &fakeRuntime{resolve: newVersion}
	writeErr := errors.New("fixture write failure")
	s := &memoryStore{err: writeErr}
	c := New(r, s, Selection{Channel: "alpha"}, nil)
	if err := c.Primary(); !errors.Is(err, writeErr) {
		t.Fatalf("Primary: %v", err)
	}
	r.resolve, r.log, s.err = oldVersion, nil, nil
	if err := c.Restart(); err != nil {
		t.Fatal(err)
	}
	want := []string{"prepare " + newVersion, "stop", "start " + newVersion}
	if v := c.Snapshot(); v.Selected != newVersion || v.Active != newVersion || v.PendingSave != "" || !slices.Equal(r.log, want) {
		t.Fatalf("restart did not use the running version: %+v, commands=%q", v, r.log)
	}
}

func TestRunningVersionRemainsVisibleDuringPreparation(t *testing.T) {
	r := &fakeRuntime{resolve: newVersion}
	c := New(r, &memoryStore{}, Selection{Channel: "latest", Version: oldVersion}, nil)
	if err := c.Primary(); err != nil {
		t.Fatal(err)
	}
	if err := c.Check(); err != nil {
		t.Fatal(err)
	}
	entered, release, done := make(chan struct{}), make(chan struct{}), make(chan error, 1)
	r.beforePrepare = func() { close(entered); <-release }
	go func() { done <- c.Apply() }()
	<-entered
	v := c.Snapshot()
	ignored := c.Stop()
	close(release)
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	if !v.Busy || !v.Running || v.Active != oldVersion || !errors.Is(ignored, ErrBusy) {
		t.Fatalf("state %+v stop %v", v, ignored)
	}
}

func TestFileStorePersistsAndRejectsInvalidState(t *testing.T) {
	store := FileStore{Directory: t.TempDir()}
	initial, err := store.Load()
	if err != nil || initial.Channel != "latest" || initial.Version != "" || initial.HistoryLimit != DefaultHistoryLimit {
		t.Fatalf("initial: %+v, %v", initial, err)
	}
	keep := withVersion(Selection{Channel: "latest", Version: oldVersion, History: []string{"0.1.9", "0.1.8", "0.1.7"}, HistoryLimit: 3}, newVersion)
	if err := store.Save(initial); err != nil {
		t.Fatal(err)
	}
	if err := store.Save(keep); err != nil {
		t.Fatal(err)
	}
	if result, err := store.Load(); err != nil || !reflect.DeepEqual(keep, result) || len(result.History) != 3 {
		t.Fatalf("load: %#v, %v", result, err)
	}
	file := filepath.Join(store.Directory, "selection.json")
	if err := os.WriteFile(file, []byte(`{"channel":"latest","version":"dsh --help"}`), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := store.Load(); err == nil || !strings.Contains(err.Error(), "未变更") {
		t.Fatalf("invalid state: %v", err)
	}
	if b, err := os.ReadFile(file); err != nil || !strings.Contains(string(b), "dsh --help") {
		t.Fatalf("record modified: %q %v", b, err)
	}
}

func TestLegacyHistoryUsesDefaultUntilRetentionIsConfigured(t *testing.T) {
	store := FileStore{Directory: t.TempDir()}
	legacy := Selection{Channel: "alpha", Version: oldVersion, History: []string{"0.1.9", "0.1.8", "0.1.7"}}
	if err := store.Save(legacy); err != nil {
		t.Fatal(err)
	}
	selected, err := store.Load()
	if err != nil {
		t.Fatal(err)
	}
	r := &fakeRuntime{resolve: newVersion}
	c := New(r, store, selected, nil)
	if snapshot := c.Snapshot(); snapshot.HistoryLimit != 1 || !slices.Equal(snapshot.History, legacy.History[:1]) {
		t.Fatalf("default history: %+v", snapshot)
	}
	if err := c.Rollback("0.1.8"); err == nil || len(r.log) != 0 {
		t.Fatalf("retired rollback was offered: %v, %v", err, r.log)
	}
	if err := c.SetHistoryLimit(4); err != nil {
		t.Fatal(err)
	}
	for _, invalid := range []int{0, MaxHistoryLimit + 1} {
		if err := c.SetHistoryLimit(invalid); err == nil {
			t.Fatalf("accepted invalid limit %d", invalid)
		}
	}
	if err := c.Check(); err != nil {
		t.Fatal(err)
	}
	if err := c.Apply(); err != nil {
		t.Fatal(err)
	}
	selected, err = store.Load()
	if err != nil || selected.HistoryLimit != 4 || !slices.Equal(selected.History, append([]string{oldVersion}, legacy.History...)) {
		t.Fatalf("configured history after switching: %+v, %v", selected, err)
	}
	reopened := New(r, store, selected, nil)
	if err := reopened.SetHistoryLimit(1); err != nil {
		t.Fatal(err)
	}
	if err := reopened.SetHistoryLimit(4); err != nil {
		t.Fatal(err)
	}
	selected, err = store.Load()
	if err != nil || selected.Version != newVersion || selected.Channel != "alpha" ||
		selected.HistoryLimit != 4 || !slices.Equal(selected.History, []string{oldVersion}) {
		t.Fatalf("pruned history or selection changed unexpectedly: %+v, %v", selected, err)
	}
}

func TestRetentionSaveFailurePreservesAvailableHistory(t *testing.T) {
	failure := errors.New("fixture save failure")
	s := &memoryStore{err: failure}
	selection := Selection{Channel: "latest", Version: oldVersion, History: []string{"0.1.9", "0.1.8"}, HistoryLimit: 3}
	c := New(&fakeRuntime{}, s, selection, nil)
	if err := c.SetHistoryLimit(1); !errors.Is(err, failure) {
		t.Fatalf("save result: %v", err)
	}
	if snapshot := c.Snapshot(); snapshot.HistoryLimit != 3 || !slices.Equal(snapshot.History, selection.History) {
		t.Fatalf("failed save affected history: %+v", snapshot)
	}
}

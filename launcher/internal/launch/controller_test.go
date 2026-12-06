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
	log                           []string
	resolve                       string
	prepareErr, startErr, stopErr error
	beforePrepare                 func()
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
	return Package{Version: version}, r.prepareErr
}
func (r *fakeRuntime) Start(_ context.Context, pkg Package) (Process, error) {
	r.log = append(r.log, "start "+pkg.Version)
	if r.startErr != nil {
		return nil, r.startErr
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
	c := New(r, s, Selection{Channel: "latest"})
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
			c := New(r, &memoryStore{}, Selection{Channel: "latest", Version: oldVersion})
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

func TestFailedTargetLaunchKeepsPriorSelection(t *testing.T) {
	r := &fakeRuntime{resolve: newVersion}
	old := Selection{Channel: "alpha", Version: oldVersion}
	s := &memoryStore{selected: old}
	c := New(r, s, old)
	if err := c.Primary(); err != nil {
		t.Fatal(err)
	}
	if err := c.Check(); err != nil {
		t.Fatal(err)
	}
	r.startErr = errors.New("fixture startup failure")
	if err := c.Apply(); !errors.Is(err, r.startErr) {
		t.Fatalf("got %v", err)
	}
	if !reflect.DeepEqual(s.selected, old) || c.Snapshot().Running {
		t.Fatalf("unexpected state: %#v", c.Snapshot())
	}
}

func TestRunningVersionRemainsVisibleDuringPreparation(t *testing.T) {
	r := &fakeRuntime{resolve: newVersion}
	c := New(r, &memoryStore{}, Selection{Channel: "latest", Version: oldVersion})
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
	if err != nil || initial.Channel != "latest" || initial.Version != "" {
		t.Fatalf("initial: %+v, %v", initial, err)
	}
	keep := withVersion(Selection{Channel: "latest", Version: oldVersion, History: []string{"0.1.9", "0.1.8", "0.1.7"}}, newVersion)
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

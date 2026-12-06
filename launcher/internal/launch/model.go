package launch

import (
	"context"
	"errors"
	"regexp"
)

const Address = "http://127.0.0.1:43827/"

var versionPattern = regexp.MustCompile(`^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9A-Za-z]+([.-][0-9A-Za-z]+)*)?(\+[0-9A-Za-z]+([.-][0-9A-Za-z]+)*)?$`)

func IsVersion(s string) bool { return len(s) <= 100 && versionPattern.MatchString(s) }

func IsChannel(s string) bool { return s == "latest" || s == "next" || s == "alpha" }

var (
	ErrBusy        = errors.New("另一个操作正在进行，请稍后重试")
	ErrNoSelection = errors.New("还没有安装 DSH Web")
)

type Selection struct {
	Channel string   `json:"channel"`
	Version string   `json:"version,omitempty"`
	History []string `json:"history,omitempty"`
}

type Snapshot struct {
	Selected, Active, Candidate, Channel, Activity, Detail, Address string
	History                                                         []string
	Running, Busy                                                   bool
}

// Package is an exact package whose official CLI passed the version check.
// The entry point is obtained via npm, not the first dsh on PATH.
type Package struct {
	Version, Node, Entry string
}

type Process interface {
	Alive() bool
	Open() error
	Stop(context.Context) error
}

type Runtime interface {
	Resolve(ctx context.Context, channel string) (string, error)
	Prepare(ctx context.Context, version string) (Package, error)
	Start(ctx context.Context, pkg Package) (Process, error)
}

type Store interface {
	Save(Selection) error
}

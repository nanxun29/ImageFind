package transfer

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"io"
	"time"
)

const Version = "0.1.1"

type Location struct {
	Kind        string `json:"kind"`
	Root        string `json:"root_id,omitempty"`
	Connection  string `json:"connection_id,omitempty"`
	Path        string `json:"path"`
	Identity    string `json:"identity,omitempty"`
	Archive     string `json:"archive_id,omitempty"`
	Fingerprint string `json:"fingerprint,omitempty"`
}
type Entry struct {
	Name     string `json:"name"`
	Path     string `json:"path"`
	Kind     string `json:"kind"`
	Size     int64  `json:"size"`
	Modified int64  `json:"modified"`
}
type Connection struct {
	persisted bool
	ID        string            `json:"id"`
	Name      string            `json:"name"`
	Type      string            `json:"type"`
	URL       string            `json:"url"`
	Username  string            `json:"username"`
	Domain    string            `json:"domain,omitempty"`
	Encrypt   bool              `json:"encrypt,omitempty"`
	HostKey   string            `json:"host_key,omitempty"`
	Secrets   map[string]string `json:"secrets,omitempty"`
	Identity  string            `json:"identity"`
	Settings  map[string]string `json:"settings,omitempty"`
}
type Capabilities struct {
	Write  bool   `json:"write"`
	Cut    bool   `json:"cut"`
	Reason string `json:"reason,omitempty"`
}
type Provider interface {
	List(context.Context, string) ([]Entry, error)
	Stat(context.Context, string) (Entry, error)
	Read(context.Context, string) (io.ReadCloser, error)
	Write(context.Context, string, io.Reader, int64) error
	Mkdir(context.Context, string) error
	Commit(context.Context, string, string) error
	Rename(context.Context, string, string) error
	Delete(context.Context, string, bool) error
	Close() error
}
type Item struct {
	Entry
	Relative      string         `json:"relative"`
	Target        string         `json:"target,omitempty"`
	Temporary     string         `json:"temporary,omitempty"`
	SHA           string         `json:"sha256,omitempty"`
	Committed     bool           `json:"committed,omitempty"`
	CommitStarted bool           `json:"commit_started,omitempty"`
	Skipped       bool           `json:"skipped,omitempty"`
	Deleted       bool           `json:"source_deleted,omitempty"`
	Meta          map[string]any `json:"meta,omitempty"`
}
type Task struct {
	ID           string         `json:"id"`
	RequestID    string         `json:"request_id,omitempty"`
	Action       string         `json:"action"`
	Source       Location       `json:"source"`
	Target       Location       `json:"target"`
	Entries      []Entry        `json:"entries"`
	Name         string         `json:"name"`
	Conflict     string         `json:"conflict"`
	Status       string         `json:"status"`
	Error        string         `json:"error,omitempty"`
	FailureStage string         `json:"failure_stage,omitempty"`
	Done         int64          `json:"done"`
	Size         int64          `json:"size"`
	Skipped      int            `json:"skipped"`
	Created      int64          `json:"created_at"`
	Updated      int64          `json:"updated_at"`
	Plan         []Item         `json:"plan,omitempty"`
	Meta         map[string]any `json:"meta,omitempty"`
}

func ID() string {
	var b [16]byte
	if _, err := rand.Read(b[:]); err != nil {
		panic(err)
	}
	return hex.EncodeToString(b[:])
}
func now() int64 { return time.Now().UnixMilli() }

var ErrMissing = errors.New("文件不存在")
var ErrReadOnly = errors.New("此位置只读")
var ErrPaused = errors.New("任务已暂停")

func terminal(s string) bool { return s == "completed" || s == "cancelled" }

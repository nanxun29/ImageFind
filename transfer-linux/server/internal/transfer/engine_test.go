package transfer

import (
	"bytes"
	"context"
	"errors"
	"io"
	"os"
	"path/filepath"
	"testing"
)

func fixture(t *testing.T) (*Engine, string, string) {
	t.Helper()
	dir := t.TempDir()
	src, dst := filepath.Join(dir, "source"), filepath.Join(dir, "target")
	for _, p := range []string{src, dst} {
		if err := os.MkdirAll(p, 0700); err != nil {
			t.Fatal(err)
		}
	}
	store, err := OpenStore(filepath.Join(dir, "data"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { store.Close() })
	return NewEngine(&Factory{Store: store, Roots: map[string]string{"source": src, "target": dst}}), src, dst
}
func file(t *testing.T, p, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(p), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(p, []byte(content), 0600); err != nil {
		t.Fatal(err)
	}
}
func taskFor(e *Engine, action string, entries ...Entry) (Task, error) {
	return e.Add(Task{Action: action, Source: Location{Kind: "local", Root: "source"}, Target: Location{Kind: "local", Root: "target"}, Entries: entries, Conflict: "rename"})
}
func TestCopyCutAndEmptyDirectories(t *testing.T) {
	for _, action := range []string{"copy", "cut"} {
		t.Run(action, func(t *testing.T) {
			e, src, dst := fixture(t)
			file(t, filepath.Join(src, "旅行", "说明.txt"), "中文内容")
			os.MkdirAll(filepath.Join(src, "旅行", "空目录"), 0700)
			job, err := taskFor(e, action, Entry{Name: "旅行", Path: "旅行", Kind: "folder"})
			if err != nil {
				t.Fatal(err)
			}
			if err = e.execute(context.Background(), &job); err != nil {
				t.Fatal(err)
			}
			got, err := os.ReadFile(filepath.Join(dst, "旅行", "说明.txt"))
			if err != nil || string(got) != "中文内容" {
				t.Fatalf("destination %s %v", got, err)
			}
			if _, err = os.Stat(filepath.Join(dst, "旅行", "空目录")); err != nil {
				t.Fatal(err)
			}
			_, err = os.Stat(filepath.Join(src, "旅行"))
			if action == "cut" && !os.IsNotExist(err) {
				t.Fatal("cut retained completed source")
			}
			if action == "copy" && err != nil {
				t.Fatal("copy removed source")
			}
		})
	}
}

type brokenDestination struct {
	Provider
	corrupt, commitFail bool
}

func (p *brokenDestination) Write(ctx context.Context, path string, r io.Reader, size int64) error {
	if p.corrupt {
		return p.Provider.Write(ctx, path, bytes.NewReader([]byte("bad")), 3)
	}
	return p.Provider.Write(ctx, path, r, size)
}
func (p *brokenDestination) Commit(ctx context.Context, from, to string) error {
	if p.commitFail {
		return errors.New("simulated commit failure")
	}
	return p.Provider.Commit(ctx, from, to)
}
func TestCutRetainsSourceOnVerificationFailure(t *testing.T) {
	e, src, dst := fixture(t)
	file(t, filepath.Join(src, "data.bin"), "original bytes")
	e.OpenProvider = func(ctx context.Context, l Location) (Provider, error) {
		p, err := e.Factory.Open(ctx, l)
		if l.Root == "target" {
			return &brokenDestination{Provider: p, corrupt: true}, err
		}
		return p, err
	}
	job, _ := taskFor(e, "cut", Entry{Name: "data.bin", Path: "data.bin"})
	if err := e.execute(context.Background(), &job); err == nil {
		t.Fatal("accepted corrupt destination")
	}
	if b, err := os.ReadFile(filepath.Join(src, "data.bin")); err != nil || string(b) != "original bytes" {
		t.Fatal("source lost")
	}
	if _, err := os.Stat(filepath.Join(dst, "data.bin")); !os.IsNotExist(err) {
		t.Fatal("published corrupt file")
	}
}
func TestCommitFailureAndRestartRecovery(t *testing.T) {
	e, src, dst := fixture(t)
	file(t, filepath.Join(src, "video.mp4"), "payload")
	broken := true
	e.OpenProvider = func(ctx context.Context, l Location) (Provider, error) {
		p, err := e.Factory.Open(ctx, l)
		if l.Root == "target" {
			return &brokenDestination{Provider: p, commitFail: broken}, err
		}
		return p, err
	}
	job, _ := taskFor(e, "cut", Entry{Name: "video.mp4", Path: "video.mp4"})
	if err := e.execute(context.Background(), &job); err == nil {
		t.Fatal("expected commit failure")
	}
	if _, err := os.Stat(filepath.Join(src, "video.mp4")); err != nil {
		t.Fatal("source removed before commit")
	}
	broken = false
	job, err := e.Store.Task(job.ID)
	if err != nil {
		t.Fatal(err)
	}
	if err = e.execute(context.Background(), &job); err != nil {
		t.Fatal(err)
	}
	b, err := os.ReadFile(filepath.Join(dst, "video.mp4"))
	if err != nil || string(b) != "payload" {
		t.Fatal("resume failed")
	}
	if _, err = os.Stat(filepath.Join(src, "video.mp4")); !os.IsNotExist(err) {
		t.Fatal("source still exists")
	}
}
func TestSkipAndRenameNeverOverwrite(t *testing.T) {
	for _, conflict := range []string{"skip", "rename"} {
		t.Run(conflict, func(t *testing.T) {
			e, src, dst := fixture(t)
			file(t, filepath.Join(src, "x.txt"), "new")
			file(t, filepath.Join(dst, "x.txt"), "existing")
			job, _ := taskFor(e, "cut", Entry{Name: "x.txt", Path: "x.txt"})
			job.Conflict = conflict
			if err := e.execute(context.Background(), &job); err != nil {
				t.Fatal(err)
			}
			b, _ := os.ReadFile(filepath.Join(dst, "x.txt"))
			if string(b) != "existing" {
				t.Fatal("overwrote target")
			}
			if conflict == "skip" {
				if _, err := os.Stat(filepath.Join(src, "x.txt")); err != nil {
					t.Fatal("skipped source removed")
				}
			} else {
				b, _ = os.ReadFile(filepath.Join(dst, "x (2).txt"))
				if string(b) != "new" {
					t.Fatal("rename failed")
				}
			}
		})
	}
}
func TestIdempotencySurvivesProgressAndRejectsDifferentInput(t *testing.T) {
	e, src, _ := fixture(t)
	file(t, filepath.Join(src, "a"), "hello")
	input := Task{Action: "copy", RequestID: "request", Source: Location{Kind: "local", Root: "source"}, Target: Location{Kind: "local", Root: "target"}, Entries: []Entry{{Name: "a", Path: "a"}}, Conflict: "rename"}
	job, err := e.Add(input)
	if err != nil {
		t.Fatal(err)
	}
	if err = e.execute(context.Background(), &job); err != nil {
		t.Fatal(err)
	}
	again, err := e.Add(input)
	if err != nil || again.ID != job.ID {
		t.Fatalf("idempotency: %v", err)
	}
	input.Entries[0].Path = "different"
	if _, err = e.Add(input); err == nil {
		t.Fatal("accepted reused ID with different request")
	}
}
func TestRootGuardsAndHiddenDirectories(t *testing.T) {
	dir := t.TempDir()
	file(t, filepath.Join(dir, ".hidden", "file"), "hello")
	p, err := OpenLocal(dir)
	if err != nil {
		t.Fatal(err)
	}
	defer p.Close()
	rows, err := p.List(context.Background(), ".hidden")
	if err != nil || len(rows) != 1 || rows[0].Path != ".hidden/file" {
		t.Fatalf("hidden directory %v %v", rows, err)
	}
	for _, bad := range []string{"../private", "a/../../private", "a\x00b"} {
		if _, err = p.Read(context.Background(), bad); err == nil {
			t.Fatal("accepted traversal", bad)
		}
	}
	outside := t.TempDir()
	if err = os.Symlink(outside, filepath.Join(dir, "escape")); err == nil {
		if _, err = p.List(context.Background(), "escape"); err == nil {
			t.Fatal("followed symlink")
		}
	}
}
func TestChangedConnectionAndEncryptedSecrets(t *testing.T) {
	e, _, _ := fixture(t)
	c := Connection{ID: ID(), Name: "server", Type: "webdav", URL: "https://one.example/dav", Username: "user", Secrets: map[string]string{"password": "never-store-this-plaintext"}}
	if err := e.Store.SaveConnection(c); err != nil {
		t.Fatal(err)
	}
	old, _ := e.Store.Connection(c.ID, false)
	if old.Secrets != nil {
		t.Fatal("public credential leak")
	}
	var b []byte
	if err := e.Store.DB.QueryRow("SELECT secrets FROM connections WHERE id=?", c.ID).Scan(&b); err != nil {
		t.Fatal(err)
	}
	if bytes.Contains(b, []byte(c.Secrets["password"])) {
		t.Fatal("plaintext database credential")
	}
	c.URL = "https://two.example/dav"
	e.Store.SaveConnection(c)
	if _, err := e.Factory.Open(context.Background(), Location{Kind: "remote", Connection: c.ID, Identity: old.Identity}); err == nil {
		t.Fatal("retargeted old task")
	}
	old.Secrets = map[string]string{"password": "stale"}
	if err := e.Store.UpdateSecrets(old); err == nil {
		t.Fatal("stale credential refresh overwrote edited connection")
	}
}

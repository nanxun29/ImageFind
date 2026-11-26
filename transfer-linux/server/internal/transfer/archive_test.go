package transfer

import (
	"archive/zip"
	"context"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func archiveTool(t *testing.T) string {
	t.Helper()
	tool := os.Getenv("TRANSFER_TEST_7ZIP")
	if tool == "" {
		t.Skip("set TRANSFER_TEST_7ZIP to run native archive integration (required in Docker build)")
	}
	return tool
}
func archiveFixture(t *testing.T, format string, password string) (*Engine, *ArchiveProvider, string) {
	t.Helper()
	tool := archiveTool(t)
	engine, src, _ := fixture(t)
	engine.Factory.SevenZip = tool
	content := filepath.Join(t.TempDir(), "content")
	os.Mkdir(content, 0700)
	file(t, filepath.Join(content, "目录", "中文.txt"), "内容✅")
	file(t, filepath.Join(content, "保留.txt"), "keep")
	os.MkdirAll(filepath.Join(content, "目录", "空目录"), 0700)
	name := "测试." + format
	archive := filepath.Join(src, name)
	args := []string{"a", "-t" + format, "-y", archive, "."}
	if password != "" {
		args = append(args, "-p"+password, "-mhe=on")
	}
	cmd := exec.Command(tool, args...)
	cmd.Dir = content
	if out, e := cmd.CombinedOutput(); e != nil {
		t.Fatalf("create: %v %s", e, out)
	}
	id := ID()
	dir := filepath.Join(engine.Store.Dir, "archives", id)
	os.MkdirAll(dir, 0700)
	b, e := os.ReadFile(archive)
	if e != nil {
		t.Fatal(e)
	}
	os.WriteFile(filepath.Join(dir, "source"), b, 0600)
	sha, _, _ := hashFile(archive)
	a := &ArchiveProvider{engine.Factory, ArchiveMeta{ID: id, Name: name, Source: Location{Kind: "local", Root: "source", Path: name}, Fingerprint: sha, Password: password}, filepath.Join(dir, "source")}
	a.meta.Entries, a.meta.Encrypted, e = a.listFile(context.Background(), a.file)
	if e != nil {
		t.Fatal(e)
	}
	if e = engine.Factory.saveArchive(a.meta); e != nil {
		t.Fatal(e)
	}
	return engine, a, archive
}
func TestArchiveCopyAndTransactionalCut(t *testing.T) {
	for _, format := range []string{"zip", "7z"} {
		t.Run(format, func(t *testing.T) {
			engine, a, original := archiveFixture(t, format, "")
			before, _, _ := hashFile(original)
			rows, e := a.List(context.Background(), "")
			if e != nil || len(rows) != 2 {
				t.Fatalf("list: %v %v", rows, e)
			}
			job, e := engine.Add(Task{Action: "cut", Source: Location{Kind: "archive", Archive: a.meta.ID, Fingerprint: a.meta.Fingerprint}, Target: Location{Kind: "local", Root: "target"}, Entries: []Entry{{Name: "目录", Path: "目录", Kind: "folder"}}})
			if e != nil {
				t.Fatal(e)
			}
			if e = engine.execute(context.Background(), &job); e != nil {
				t.Fatal(e)
			}
			b, e := os.ReadFile(filepath.Join(engine.Factory.Roots["target"], "目录", "中文.txt"))
			if e != nil || string(b) != "内容✅" {
				t.Fatalf("output: %q %v", b, e)
			}
			if _, e = os.Stat(filepath.Join(engine.Factory.Roots["target"], "目录", "空目录")); e != nil {
				t.Fatal(e)
			}
			hash, _, _ := hashFile(original)
			if hash == before {
				t.Fatal("source was not rewritten")
			}
			backup := original + ".imagefind-backup-" + job.ID
			hash, _, e = hashFile(backup)
			if e != nil || hash != before {
				t.Fatal("original backup missing or changed", e)
			}
			remaining, _, e := a.listFile(context.Background(), original)
			if e != nil || len(remaining) != 1 || remaining[0].Name != "保留.txt" {
				t.Fatalf("remaining: %v %v", remaining, e)
			}
		})
	}
}
func TestEncryptedArchivePasswordAndCopyOnly(t *testing.T) {
	_, a, _ := archiveFixture(t, "7z", "fixture-password")
	if !a.meta.Encrypted || a.Capabilities().Cut {
		t.Fatal("encrypted archive must be copy only")
	}
	r, e := a.Read(context.Background(), "目录/中文.txt")
	if e != nil {
		t.Fatal(e)
	}
	data, e := io.ReadAll(r)
	r.Close()
	if e != nil || string(data) != "内容✅" {
		t.Fatalf("decrypted %q %v", data, e)
	}
	a.meta.Password = "wrong"
	if _, _, e = a.listFile(context.Background(), a.file); e == nil {
		t.Fatal("wrong password accepted")
	}
	a.meta.Name = "test.rar"
	a.meta.Encrypted = false
	if a.Capabilities().Cut {
		t.Fatal("RAR cut enabled")
	}
}
func TestArchiveRejectsTraversal(t *testing.T) {
	tool := archiveTool(t)
	engine, _, _ := fixture(t)
	engine.Factory.SevenZip = tool
	name := filepath.Join(t.TempDir(), "unsafe.zip")
	f, _ := os.Create(name)
	z := zip.NewWriter(f)
	w, _ := z.Create("../escape.txt")
	io.WriteString(w, "unsafe")
	z.Close()
	f.Close()
	a := &ArchiveProvider{factory: engine.Factory, file: name}
	if _, _, e := a.listFile(context.Background(), name); e == nil {
		t.Fatal("traversal accepted")
	}
}

func TestArchiveExternalMutationPreservesSource(t *testing.T) {
	engine, a, original := archiveFixture(t, "7z", "")
	target, err := engine.Factory.Open(context.Background(), Location{Kind: "local", Root: "target"})
	if err != nil {
		t.Fatal(err)
	}
	defer target.Close()
	data := []byte("replacement outside application")
	if err = os.WriteFile(original, data, 0600); err != nil {
		t.Fatal(err)
	}
	job := Task{ID: ID(), Meta: map[string]any{}, Plan: []Item{{Entry: Entry{Name: "空目录", Path: "目录/空目录", Kind: "folder"}, Committed: true}}}
	if a.CommitCut(context.Background(), &job, target, func() error { return nil }) == nil {
		t.Fatal("changed archive rewritten")
	}
	got, _ := os.ReadFile(original)
	if string(got) != string(data) {
		t.Fatal("external source changed")
	}
}

func TestArchiveDeletionJournalPreservesSkippedChildren(t *testing.T) {
	job := Task{Meta: map[string]any{"archive_removed": []string{"目录/成功.txt"}}, Plan: []Item{{Entry: Entry{Path: "目录", Kind: "folder"}, Committed: true}, {Entry: Entry{Path: "目录/成功.txt"}, Committed: true}, {Entry: Entry{Path: "目录/跳过.txt"}, Skipped: true}}}
	markArchiveDeleted(&job)
	if job.Plan[0].Deleted || !job.Plan[1].Deleted || job.Plan[2].Deleted {
		t.Fatal("inaccurate source deletion journal")
	}
}
func TestRARReadAndCopyOnly(t *testing.T) {
	tool := archiveTool(t)
	base := strings.ToLower(filepath.Base(tool))
	if base == "7za.exe" || base == "7za" || base == "7zr.exe" || base == "7zr" {
		t.Skip("reduced development helper lacks RAR; Docker uses full 7zz")
	}
	engine, _, _ := fixture(t)
	engine.Factory.SevenZip = tool
	a := &ArchiveProvider{factory: engine.Factory, file: "testdata/rar5-stored.rar", meta: ArchiveMeta{Name: "fixture.rar"}}
	var err error
	a.meta.Entries, a.meta.Encrypted, err = a.listFile(context.Background(), a.file)
	if err != nil || len(a.meta.Entries) != 1 {
		t.Fatalf("RAR index: %v %v", a.meta.Entries, err)
	}
	if a.Capabilities().Cut {
		t.Fatal("RAR must be copy only")
	}
	r, err := a.Read(context.Background(), "helloworld.txt")
	if err != nil {
		t.Fatal(err)
	}
	data, err := io.ReadAll(r)
	r.Close()
	if err != nil || string(data) != "hello libarchive test suite!\n" {
		t.Fatalf("RAR payload: %q %v", data, err)
	}
}

func TestArchiveOutputBound(t *testing.T) {
	for _, content := range []string{"larger-than-index", "x"} {
		reader := &boundedArchiveReader{ReadCloser: io.NopCloser(strings.NewReader(content)), remaining: 3}
		if _, err := io.ReadAll(reader); err == nil {
			t.Fatal("accepted inconsistent archive output", content)
		}
	}
	reader := &boundedArchiveReader{ReadCloser: io.NopCloser(strings.NewReader("abc")), remaining: 3}
	data, err := io.ReadAll(reader)
	if err != nil || string(data) != "abc" {
		t.Fatal(string(data), err)
	}
}

func TestArchivePasswordPromptPlatforms(t *testing.T) {
	const body = "Path = fixture.txt\nSize = 7\n\n"
	for _, prompt := range []string{"", "\nEnter password:\n", "\r\nEnter password (will not be echoed):\r\n", "Enter password: "} {
		if got := archiveIndexText([]byte(prompt + body)); got != body {
			t.Fatalf("%q => %q", prompt, got)
		}
	}
}

func TestErrorRedactsSignedURLs(t *testing.T) {
	got := redactError(&testError{"Get https://host/file?authorization=secret: refused"})
	if strings.Contains(got, "secret") || strings.Contains(got, "host") {
		t.Fatal(got)
	}
}

type testError struct{ message string }

func (e *testError) Error() string { return e.message }

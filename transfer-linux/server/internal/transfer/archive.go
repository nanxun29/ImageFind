package transfer

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"strconv"
	"strings"
)

type ArchiveMeta struct {
	ID          string   `json:"id"`
	Source      Location `json:"source"`
	Fingerprint string   `json:"fingerprint"`
	Name        string   `json:"name"`
	Password    string   `json:"password,omitempty"`
	Encrypted   bool     `json:"encrypted"`
	Entries     []Entry  `json:"entries"`
	Invalidated bool     `json:"invalidated,omitempty"`
}
type ArchiveProvider struct {
	factory *Factory
	meta    ArchiveMeta
	file    string
}

func (f *Factory) archiveMeta(id string) (ArchiveMeta, error) {
	var m ArchiveMeta
	if !validID(id) {
		return m, errors.New("无效归档标识")
	}
	b, e := f.Store.Get("archive:" + id)
	if e != nil {
		return m, e
	}
	b, e = f.Store.unseal(b)
	if e != nil {
		return m, e
	}
	e = json.Unmarshal(b, &m)
	return m, e
}
func (f *Factory) saveArchive(m ArchiveMeta) error {
	b, e := json.Marshal(m)
	if e != nil {
		return e
	}
	return f.Store.Set("archive:"+m.ID, f.Store.seal(b))
}
func (f *Factory) openArchive(ctx context.Context, l Location) (*ArchiveProvider, error) {
	m, e := f.archiveMeta(l.Archive)
	if e != nil {
		return nil, e
	}
	if m.Invalidated || l.Fingerprint != "" && m.Fingerprint != l.Fingerprint {
		return nil, errors.New("压缩包已更新，请重新打开")
	}
	return &ArchiveProvider{f, m, filepath.Join(f.Store.Dir, "archives", m.ID, "source")}, nil
}
func (a *ArchiveProvider) command(ctx context.Context, args ...string) *exec.Cmd {
	cmd := exec.CommandContext(ctx, a.factory.SevenZip, args...)
	cmd.Env = append(os.Environ(), "LC_ALL=C.UTF-8")
	if a.meta.Password != "" {
		cmd.Stdin = strings.NewReader(a.meta.Password + "\n" + a.meta.Password + "\n")
	}
	return cmd
}
func (a *ArchiveProvider) listFile(ctx context.Context, file string) ([]Entry, bool, error) {
	args := []string{"l", "-slt", "-ba", "-sccUTF-8"}
	args = append(args, "--", file)
	cmd := a.command(ctx, args...)
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	data, e := cmd.Output()
	if e != nil {
		return nil, true, errors.New("无法读取压缩包：请检查密码、完整性或格式支持")
	}
	rows := []Entry{}
	seen := map[string]bool{}
	encrypted := false
	var total int64
	index := archiveIndexText(data)
	// With redirected stdin 7-Zip prompts only when necessary; an empty -p
	// switch supplies an empty password rather than requesting stdin.
	for _, block := range strings.Split(index, "\n\n") {
		values := map[string]string{}
		for _, line := range strings.Split(block, "\n") {
			if line == "" {
				continue
			}
			key, value, ok := strings.Cut(line, " = ")
			if !ok {
				return nil, false, errors.New("归档索引包含无法安全表示的文件名")
			}
			if _, dup := values[key]; dup {
				return nil, false, errors.New("归档索引字段重复")
			}
			values[key] = value
		}
		raw := values["Path"]
		if raw == "" {
			continue
		}
		p, e := clean(raw)
		if e != nil || p == "" || strings.HasPrefix(raw, "/") || strings.ContainsAny(raw, "\r\n") {
			return nil, false, errors.New("归档包含越界或异常路径")
		}
		if seen[p] {
			return nil, false, errors.New("归档包含重名条目")
		}
		seen[p] = true
		if values["Symbolic Link"] != "" || values["Hard Link"] != "" || strings.Contains(values["Attributes"], "l") {
			return nil, false, errors.New("不处理归档链接或特殊文件")
		}
		for _, mode := range strings.Fields(values["Attributes"] + " " + values["Mode"]) {
			if len(mode) >= 10 && strings.ContainsAny(mode[:1], "bcpst") {
				return nil, false, errors.New("不处理归档特殊文件")
			}
		}
		k := kind(p)
		if values["Folder"] == "+" || strings.HasPrefix(values["Attributes"], "D") {
			k = "folder"
		}
		size, _ := strconv.ParseInt(values["Size"], 10, 64)
		if size < 0 {
			return nil, false, errors.New("归档大小无效")
		}
		if k == "folder" {
			size = 0
		}
		total += size
		if total < 0 {
			return nil, false, errors.New("归档大小超限")
		}
		if values["Encrypted"] == "+" {
			encrypted = true
		}
		rows = append(rows, Entry{Name: path.Base(p), Path: p, Kind: k, Size: size})
	}
	info, e := os.Stat(file)
	if e != nil {
		return nil, false, e
	}
	if total > 1<<30 && total > info.Size()*1000 {
		return nil, false, errors.New("压缩包膨胀比例异常")
	}
	// Explicitly synthesize implicit parent directories for ZIPs without folder records.
	parents := []Entry{}
	for _, r := range rows {
		for p := path.Dir(r.Path); p != "." && p != ""; p = path.Dir(p) {
			if !seen[p] {
				seen[p] = true
				parents = append(parents, Entry{Name: path.Base(p), Path: p, Kind: "folder"})
			}
		}
	}
	rows = append(rows, parents...)
	return rows, encrypted, nil
}

func archiveIndexText(data []byte) string {
	index := strings.TrimLeft(strings.ReplaceAll(string(data), "\r\n", "\n"), "\n")
	for _, prompt := range []string{"Enter password (will not be echoed):", "Enter password:"} {
		if rest, ok := strings.CutPrefix(index, prompt); ok {
			return strings.TrimLeft(rest, "\n ")
		}
	}
	return index
}
func (a *ArchiveProvider) Capabilities() Capabilities {
	can := !a.meta.Encrypted && (strings.EqualFold(path.Ext(a.meta.Name), ".zip") || strings.EqualFold(path.Ext(a.meta.Name), ".7z")) && a.meta.Source.Kind == "local"
	if can {
		local, err := OpenLocal(a.factory.Roots[a.meta.Source.Root])
		if err != nil {
			can = false
		} else {
			can = localWritable(local, path.Dir(a.meta.Source.Path))
			local.Close()
		}
	}
	reason := ""
	if !can {
		reason = "RAR、加密归档和只读来源仅支持解压复制"
	}
	return Capabilities{Write: false, Cut: can, Reason: reason}
}
func (a *ArchiveProvider) List(ctx context.Context, p string) ([]Entry, error) {
	p, e := clean(p)
	if e != nil {
		return nil, e
	}
	rows := []Entry{}
	for _, entry := range a.meta.Entries {
		parent := path.Dir(entry.Path)
		if parent == "." {
			parent = ""
		}
		if parent == p {
			rows = append(rows, entry)
		}
	}
	return rows, nil
}
func (a *ArchiveProvider) Stat(ctx context.Context, p string) (Entry, error) {
	p, e := clean(p)
	if e != nil {
		return Entry{}, e
	}
	if p == "" {
		return Entry{Kind: "folder"}, nil
	}
	for _, entry := range a.meta.Entries {
		if entry.Path == p {
			return entry, nil
		}
	}
	return Entry{}, ErrMissing
}

type processReader struct {
	io.ReadCloser
	cmd    *exec.Cmd
	cancel context.CancelFunc
	done   bool
}

func (p *processReader) Read(b []byte) (int, error) {
	n, e := p.ReadCloser.Read(b)
	if e == io.EOF && !p.done {
		p.done = true
		if x := p.cmd.Wait(); x != nil {
			return n, errors.New("归档提取失败，请检查密码和文件完整性")
		}
	}
	return n, e
}
func (p *processReader) Close() error {
	p.cancel()
	p.ReadCloser.Close()
	if !p.done {
		p.done = true
		_ = p.cmd.Wait()
	}
	return nil
}
func (a *ArchiveProvider) Read(ctx context.Context, p string) (io.ReadCloser, error) {
	entry, e := a.Stat(ctx, p)
	if e != nil {
		return nil, e
	}
	if entry.Kind == "folder" || entry.Size > 20<<30 {
		return nil, errors.New("条目不支持提取或超过 20 GiB 限制")
	}
	ctx, cancel := context.WithCancel(ctx)
	args := []string{"x", "-so", "-spd", "-sccUTF-8"}
	args = append(args, "--", a.file, entry.Path)
	cmd := a.command(ctx, args...)
	pipe, e := cmd.StdoutPipe()
	if e != nil {
		cancel()
		return nil, e
	}
	if e = cmd.Start(); e != nil {
		cancel()
		return nil, e
	}
	return &boundedArchiveReader{ReadCloser: &processReader{ReadCloser: pipe, cmd: cmd, cancel: cancel}, remaining: entry.Size}, nil
}

type boundedArchiveReader struct {
	io.ReadCloser
	remaining int64
}

func (r *boundedArchiveReader) Read(b []byte) (int, error) {
	if len(b) == 0 {
		return 0, nil
	}
	if r.remaining == 0 {
		var extra [1]byte
		n, e := r.ReadCloser.Read(extra[:])
		if n > 0 {
			r.Close()
			return 0, errors.New("归档输出超过索引大小，已停止解压")
		}
		return 0, e
	}
	if int64(len(b)) > r.remaining {
		b = b[:r.remaining]
	}
	n, e := r.ReadCloser.Read(b)
	r.remaining -= int64(n)
	if e == io.EOF && r.remaining > 0 {
		return n, io.ErrUnexpectedEOF
	}
	return n, e
}
func (a *ArchiveProvider) Write(context.Context, string, io.Reader, int64) error { return ErrReadOnly }
func (a *ArchiveProvider) Mkdir(context.Context, string) error                   { return ErrReadOnly }
func (a *ArchiveProvider) Commit(context.Context, string, string) error          { return ErrReadOnly }
func (a *ArchiveProvider) Rename(context.Context, string, string) error          { return ErrReadOnly }
func (a *ArchiveProvider) Delete(context.Context, string, bool) error            { return ErrReadOnly }
func (a *ArchiveProvider) Close() error                                          { return nil }
func (s *Server) openArchive(w http.ResponseWriter, r *http.Request) {
	var l Location
	if e := decode(w, r, &l); e != nil {
		fail(w, 400, e)
		return
	}
	if l.Kind != "local" || kind(l.Path) != "archive" {
		fail(w, 400, errors.New("请先将压缩包保存到已挂载的本机目录"))
		return
	}
	lower := strings.ToLower(l.Path)
	if strings.Contains(lower, ".part") || strings.HasSuffix(lower, ".001") {
		fail(w, 400, errors.New("暂不支持分卷包"))
		return
	}
	p, e := s.Factory.Open(r.Context(), l)
	if e != nil {
		fail(w, 400, e)
		return
	}
	defer p.Close()
	info, e := p.Stat(r.Context(), l.Path)
	if e != nil {
		fail(w, 400, e)
		return
	}
	if e = spaceCheck(s.Store.Dir, info.Size+32<<20); e != nil {
		fail(w, 400, e)
		return
	}
	m := ArchiveMeta{ID: ID(), Source: l, Name: info.Name}
	dir := filepath.Join(s.Store.Dir, "archives", m.ID)
	if e = os.MkdirAll(dir, 0700); e != nil {
		fail(w, 500, e)
		return
	}
	source, e := p.Read(r.Context(), l.Path)
	if e != nil {
		fail(w, 400, e)
		return
	}
	out, e := os.OpenFile(filepath.Join(dir, "source"), os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if e != nil {
		source.Close()
		fail(w, 500, e)
		return
	}
	_, e = io.Copy(out, &contextReader{r.Context(), source})
	source.Close()
	if e == nil {
		e = out.Sync()
	}
	out.Close()
	if e != nil {
		fail(w, 400, e)
		return
	}
	m.Fingerprint, _, e = hashFile(filepath.Join(dir, "source"))
	if e != nil {
		fail(w, 400, e)
		return
	}
	a := &ArchiveProvider{s.Factory, m, filepath.Join(dir, "source")}
	m.Entries, m.Encrypted, e = a.listFile(r.Context(), a.file)
	a.meta = m
	if x := s.Factory.saveArchive(m); x != nil {
		fail(w, 500, x)
		return
	}
	if e != nil {
		respond(w, 409, map[string]any{"error": e.Error(), "archive_id": m.ID, "fingerprint": m.Fingerprint})
		return
	}
	respond(w, 200, map[string]any{"archive_id": m.ID, "fingerprint": m.Fingerprint, "name": m.Name, "capabilities": a.Capabilities()})
}
func (s *Server) archivePassword(w http.ResponseWriter, r *http.Request) {
	s.Factory.archiveMu.Lock()
	defer s.Factory.archiveMu.Unlock()
	m, e := s.Factory.archiveMeta(r.PathValue("id"))
	if e != nil {
		fail(w, 404, e)
		return
	}
	var body struct {
		Password string `json:"password"`
	}
	if e = decode(w, r, &body); e != nil {
		fail(w, 400, e)
		return
	}
	m.Password = body.Password
	a := &ArchiveProvider{s.Factory, m, filepath.Join(s.Store.Dir, "archives", m.ID, "source")}
	m.Entries, m.Encrypted, e = a.listFile(r.Context(), a.file)
	if e != nil {
		fail(w, 400, e)
		return
	}
	if e = s.Factory.saveArchive(m); e != nil {
		fail(w, 500, e)
		return
	}
	respond(w, 200, map[string]any{"archive_id": m.ID, "fingerprint": m.Fingerprint, "name": m.Name})
}
func (a *ArchiveProvider) CommitCut(ctx context.Context, t *Task, target Provider, checkpoint func() error) error {
	a.factory.archiveMu.Lock()
	defer a.factory.archiveMu.Unlock()
	m, e := a.factory.archiveMeta(a.meta.ID)
	if e != nil {
		return e
	}
	if m.Invalidated {
		return errors.New("原包已更新，请重新打开")
	}
	if !a.Capabilities().Cut {
		return errors.New(a.Capabilities().Reason)
	}
	src, e := a.factory.Open(ctx, m.Source)
	if e != nil {
		return e
	}
	defer src.Close()
	local, ok := src.(*Local)
	if !ok {
		return ErrReadOnly
	}
	remove := []string{}
	removed := map[string]bool{}
	for _, item := range t.Plan {
		if !item.Committed || item.Skipped || item.Kind == "folder" {
			continue
		}
		if library, ok := target.(*Library); ok {
			if e = library.Verify(ctx, &item); e != nil {
				return e
			}
		}
		h, e := digestProvider(ctx, target, item.Target)
		if e != nil {
			return e
		}
		if h != item.SHA {
			return errors.New("目标内容已变化，原包保留")
		}
		remove = append(remove, item.Path)
		removed[item.Path] = true
	}
	for _, item := range t.Plan {
		if !item.Committed || item.Skipped || item.Kind != "folder" {
			continue
		}
		all := true
		for _, entry := range m.Entries {
			if entry.Kind != "folder" && strings.HasPrefix(entry.Path, item.Path+"/") && !removed[entry.Path] {
				all = false
			}
		}
		if all {
			remove = append(remove, item.Path)
		}
	}
	if len(remove) == 0 {
		return nil
	}
	if t.Meta == nil {
		t.Meta = map[string]any{}
	}
	original := m.Source.Path
	parent := path.Dir(original)
	replacement := join(parent, ".imagefind-"+t.ID+path.Ext(m.Name))
	backup := join(parent, path.Base(original)+".imagefind-backup-"+t.ID)
	// A committed replacement may precede the task checkpoint on process death.
	if wanted, _ := t.Meta["archive_new_sha"].(string); wanted != "" {
		h, _ := digestProvider(ctx, src, original)
		if h == wanted {
			m.Invalidated = true
			return a.factory.saveArchive(m)
		}
	}
	current, e := digestProvider(ctx, src, original)
	if e != nil {
		return e
	}
	if current != m.Fingerprint {
		return errors.New("原压缩包指纹变化，禁止回写")
	}
	if e = spaceCheck(a.factory.Store.Dir, infoSize(a.file)*2+32<<20); e != nil {
		return e
	}
	file, e := os.Open(a.file)
	if e != nil {
		return e
	}
	e = local.Write(ctx, replacement, file, infoSize(a.file))
	file.Close()
	if e != nil {
		return e
	}
	physical, closer, e := archiveWorkingFile(local, replacement)
	if e != nil {
		return e
	}
	defer closer()
	args := append([]string{"d", "-spd", "--", physical}, remove...)
	cmd := a.command(ctx, args...)
	closeDirectory, e := configureArchiveDirectory(cmd, local, replacement)
	if e != nil {
		return e
	}
	defer closeDirectory()
	if e = cmd.Run(); e != nil {
		return errors.New("重建压缩包失败，原包保留")
	}
	candidate := filepath.Join(a.factory.Store.Dir, "archives", m.ID, "rebuilt-"+t.ID)
	r, e := local.Read(ctx, replacement)
	if e != nil {
		return e
	}
	out, e := os.Create(candidate)
	if e != nil {
		r.Close()
		return e
	}
	_, e = io.Copy(out, r)
	out.Close()
	r.Close()
	if e != nil {
		return e
	}
	defer os.Remove(candidate)
	rows, _, e := a.listFile(ctx, candidate)
	if e != nil {
		return e
	}
	expected := map[string]Entry{}
	for _, entry := range m.Entries {
		keep := true
		for _, p := range remove {
			if entry.Path == p || strings.HasPrefix(entry.Path, p+"/") {
				keep = false
			}
		}
		if keep {
			expected[entry.Path] = entry
		}
	}
	if len(rows) != len(expected) {
		return errors.New("新包条目校验失败，原包保留")
	}
	other := *a
	other.file = candidate
	other.meta.Entries = rows
	for _, entry := range rows {
		old, ok := expected[entry.Path]
		if !ok || old.Size != entry.Size || old.Kind != entry.Kind {
			return errors.New("新包内容不一致")
		}
		if entry.Kind != "folder" {
			h1, e := digestProvider(ctx, a, entry.Path)
			if e != nil {
				return e
			}
			h2, e := digestProvider(ctx, &other, entry.Path)
			if e != nil {
				return e
			}
			if h1 != h2 {
				return errors.New("剩余内容哈希校验失败")
			}
		}
	}
	newSHA, _, e := hashFile(candidate)
	if e != nil {
		return e
	}
	t.Meta["archive_new_sha"] = newSHA
	t.Meta["archive_removed"] = remove
	if e = checkpoint(); e != nil {
		return e
	}
	if _, e = local.Stat(ctx, backup); errors.Is(e, ErrMissing) {
		f, e := os.Open(a.file)
		if e != nil {
			return e
		}
		e = local.Write(ctx, backup, f, infoSize(a.file))
		f.Close()
		if e != nil {
			return e
		}
	}
	if h, e := digestProvider(ctx, local, backup); e != nil || h != m.Fingerprint {
		return errors.New("原包备份校验失败")
	}
	if current, e = digestProvider(ctx, src, original); e != nil || current != m.Fingerprint {
		return errors.New("原包在重建期间变化，禁止替换")
	}
	if e = ctx.Err(); e != nil {
		return e
	}
	if e = syncLocalFile(local, replacement); e != nil {
		return e
	}
	if e = local.root.Rename(replacement, original); e != nil {
		return e
	}
	if e = syncLocalDirectory(local, path.Dir(original)); e != nil {
		return e
	}
	m.Invalidated = true
	if e = a.factory.saveArchive(m); e != nil {
		return e
	}
	markArchiveDeleted(t)
	return nil
}

func markArchiveDeleted(t *Task) {
	data, _ := json.Marshal(t.Meta["archive_removed"])
	var removed []string
	_ = json.Unmarshal(data, &removed)
	for i := range t.Plan {
		for _, name := range removed {
			if t.Plan[i].Path == name || strings.HasPrefix(t.Plan[i].Path, name+"/") {
				t.Plan[i].Deleted = true
				break
			}
		}
	}
}
func infoSize(p string) int64 {
	s, e := os.Stat(p)
	if e != nil {
		return 0
	}
	return s.Size()
}

var _ = fmt.Sprint

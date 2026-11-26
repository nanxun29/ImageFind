package transfer

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync"
	"time"
)

type Engine struct {
	OpenProvider func(context.Context, Location) (Provider, error)
	Factory      *Factory
	Store        *Store
	mu           sync.Mutex
	running      map[string]context.CancelFunc
	wg           sync.WaitGroup
	ctx          context.Context
	cancel       context.CancelFunc
}

func NewEngine(f *Factory) *Engine {
	ctx, cancel := context.WithCancel(context.Background())
	return &Engine{Factory: f, Store: f.Store, running: map[string]context.CancelFunc{}, ctx: ctx, cancel: cancel}
}
func (e *Engine) Start() error {
	tasks, err := e.Store.Tasks()
	if err != nil {
		return err
	}
	for i := range tasks {
		t := &tasks[i]
		if !terminal(t.Status) && t.Status != "paused" && t.Status != "failed" {
			t.Status = "queued"
			if err = e.Store.SaveTask(t); err != nil {
				return err
			}
		}
	}
	e.wg.Add(1)
	go func() {
		defer e.wg.Done()
		tick := time.NewTicker(time.Second)
		defer tick.Stop()
		for {
			select {
			case <-e.ctx.Done():
				return
			case <-tick.C:
				e.tick()
			}
		}
	}()
	e.wg.Add(1)
	go func() {
		defer e.wg.Done()
		timer := time.NewTicker(30 * time.Second)
		defer timer.Stop()
		for {
			select {
			case <-e.ctx.Done():
				return
			case <-timer.C:
				e.refreshMediaStatus(e.ctx)
			}
		}
	}()
	return nil
}
func (e *Engine) Stop() {
	e.cancel()
	e.mu.Lock()
	for _, cancel := range e.running {
		cancel()
	}
	e.mu.Unlock()
	e.wg.Wait()
}
func (e *Engine) tick() {
	e.mu.Lock()
	defer e.mu.Unlock()
	tasks, err := e.Store.Tasks()
	if err != nil {
		return
	}
	for i := len(tasks) - 1; i >= 0 && len(e.running) < 2; i-- {
		t := tasks[i]
		if _, ok := e.running[t.ID]; ok || t.Status != "queued" {
			continue
		}
		ctx, cancel := context.WithCancel(e.ctx)
		e.running[t.ID] = cancel
		e.wg.Add(1)
		go func() {
			defer e.wg.Done()
			e.run(ctx, &t)
			cancel()
			e.mu.Lock()
			delete(e.running, t.ID)
			e.mu.Unlock()
		}()
	}
}
func (e *Engine) Add(t Task) (Task, error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	switch t.Action {
	case "copy", "cut", "delete", "mkdir", "rename":
	default:
		return t, errors.New("无效操作")
	}
	if t.Conflict == "" {
		t.Conflict = "rename"
	}
	if t.Conflict != "rename" && t.Conflict != "skip" {
		return t, errors.New("同名策略仅支持改名或跳过")
	}
	var err error
	t.Source, err = e.Factory.Snapshot(t.Source)
	if err != nil {
		return t, err
	}
	if t.Action == "copy" || t.Action == "cut" {
		t.Target, err = e.Factory.Snapshot(t.Target)
		if err != nil {
			return t, err
		}
		if t.Target.Kind == "archive" {
			return t, errors.New("不支持向压缩包内粘贴")
		}
	}
	if t.Action == "mkdir" || t.Action == "rename" {
		if err = validateName(t.Name); err != nil {
			return t, err
		}
	}
	if t.Action != "mkdir" && len(t.Entries) == 0 {
		return t, errors.New("请选择文件")
	}
	for _, entry := range t.Entries {
		if _, err = clean(entry.Path); err != nil {
			return t, err
		}
	}
	input, _ := json.Marshal(struct {
		Action         string
		Source, Target Location
		Entries        []Entry
		Name, Conflict string
	}{t.Action, t.Source, t.Target, t.Entries, t.Name, t.Conflict})
	requestHash := fingerprint(string(input))
	if len(t.RequestID) > 200 {
		return t, errors.New("请求编号过长")
	}
	if t.RequestID != "" {
		var id string
		if e.Store.DB.QueryRow("SELECT id FROM tasks WHERE request_id=?", t.RequestID).Scan(&id) == nil {
			old, err := e.Store.Task(id)
			if err != nil {
				return t, err
			}
			if str(old.Meta["request_hash"]) != requestHash {
				return t, errors.New("相同请求编号的操作内容不一致")
			}
			return old, nil
		}
	}

	t.ID = ID()
	t.Status = "queued"
	t.Created = now()
	t.Meta = map[string]any{"request_hash": requestHash}
	t.Plan = nil
	t.Done = 0
	t.Size = 0
	t.Error = ""
	t.Updated = t.Created
	return t, e.Store.SaveTask(&t)
}
func (e *Engine) Control(id, action string) error {
	e.mu.Lock()
	defer e.mu.Unlock()
	t, err := e.Store.Task(id)
	if err != nil {
		return err
	}
	switch action {
	case "pause", "cancel":
		if terminal(t.Status) {
			return nil
		}
		if cancel := e.running[id]; cancel != nil {
			cancel()
		}
		if action == "pause" {
			t.Status = "paused"
		} else {
			t.Status = "cancelled"
		}
	case "resume":
		if terminal(t.Status) {
			return errors.New("任务已结束")
		}
		if _, ok := e.running[id]; ok {
			return errors.New("正在停止，请稍后重试")
		}
		t.Status = "queued"
		t.Error = ""
	case "clear":
		if !terminal(t.Status) && t.Status != "failed" {
			return errors.New("请先停止任务")
		}
		if _, ok := e.running[id]; ok {
			return errors.New("任务仍在停止")
		}
		if err = e.Store.ClearCache(id); err != nil {
			return err
		}
		_, err = e.Store.DB.Exec("DELETE FROM tasks WHERE id=?", id)
		return err
	default:
		return errors.New("无效任务操作")
	}
	return e.Store.SaveTask(&t)
}
func (e *Engine) save(ctx context.Context, t *Task, status string) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	e.mu.Lock()
	defer e.mu.Unlock()
	old, err := e.Store.Task(t.ID)
	if err != nil {
		return err
	}
	if old.Status == "paused" || old.Status == "cancelled" {
		return ErrPaused
	}
	t.Status = status
	return e.Store.SaveTask(t)
}
func (e *Engine) run(ctx context.Context, t *Task) {
	err := e.execute(ctx, t)
	if err == nil {
		_ = e.Store.ClearCache(t.ID)
		return
	}
	e.mu.Lock()
	defer e.mu.Unlock()
	current, x := e.Store.Task(t.ID)
	if x != nil {
		return
	}
	if current.Status == "paused" || current.Status == "cancelled" {
		return
	}
	t.FailureStage = t.Status
	if ctx.Err() != nil {
		t.Status = "queued"
		t.Error = "服务停止后自动恢复"
	} else {
		t.Status = "failed"
		t.Error = redactError(err)
	}
	_ = e.Store.SaveTask(t)
}
func (e *Engine) enumerate(ctx context.Context, p Provider, entries []Entry) ([]Item, error) {
	out := []Item{}
	seen := map[string]bool{}
	var walk func(Entry, string, int) error
	walk = func(selected Entry, relative string, depth int) error {
		if err := ctx.Err(); err != nil {
			return err
		}
		if depth > 128 {
			return errors.New("目录层级超过 128 层")
		}
		name, err := clean(selected.Path)
		if err != nil {
			return err
		}
		if seen[name] {
			return nil
		}
		seen[name] = true
		actual, err := p.Stat(ctx, name)
		if err != nil {
			return err
		}
		if selected.Name != "" {
			actual.Name = selected.Name
		}
		if err = validateName(actual.Name); err != nil {
			return err
		}
		out = append(out, Item{Entry: actual, Relative: relative, Meta: map[string]any{}})
		if actual.Kind == "folder" {
			children, err := p.List(ctx, name)
			if err != nil {
				return err
			}
			for _, child := range children {
				if err = walk(child, join(relative, actual.Name), depth+1); err != nil {
					return err
				}
			}
		}
		return nil
	}
	for _, entry := range entries {
		if err := walk(entry, "", 0); err != nil {
			return nil, err
		}
	}
	return out, nil
}
func (e *Engine) execute(ctx context.Context, t *Task) error {
	if t.Source.Kind == "archive" && str(t.Meta["archive_new_sha"]) != "" {
		m, x := e.Factory.archiveMeta(t.Source.Archive)
		if x == nil {
			p, x := e.Factory.Open(ctx, m.Source)
			if x == nil {
				hash, x := digestProvider(ctx, p, m.Source.Path)
				p.Close()
				if x == nil && hash == str(t.Meta["archive_new_sha"]) {
					m.Invalidated = true
					if x = e.Factory.saveArchive(m); x != nil {
						return x
					}
					markArchiveDeleted(t)
					return e.save(ctx, t, "completed")
				}
			}
		}
	}
	source, err := e.open(ctx, t.Source)
	if err != nil {
		return err
	}
	defer source.Close()
	if t.Action == "mkdir" {
		err = source.Mkdir(ctx, join(t.Source.Path, t.Name))
		if err != nil {
			return err
		}
		return e.save(ctx, t, "completed")
	}
	if t.Action == "rename" {
		if len(t.Entries) != 1 {
			return errors.New("重命名仅支持单项")
		}
		from := t.Entries[0].Path
		to := join(path.Dir(from), t.Name)
		if from != to {
			if err = source.Rename(ctx, from, to); err != nil {
				return err
			}
		}
		return e.save(ctx, t, "completed")
	}
	if t.Source.Kind == "archive" && t.Action == "delete" {
		return errors.New("不支持包内独立删除")
	}
	if t.Plan == nil {
		if err = e.save(ctx, t, "enumerating"); err != nil {
			return err
		}
		t.Plan, err = e.enumerate(ctx, source, t.Entries)
		if err != nil {
			return err
		}
		for _, item := range t.Plan {
			if item.Kind != "folder" {
				t.Size += item.Size
			}
		}
		if err = e.save(ctx, t, "queued"); err != nil {
			return err
		}
	}
	if t.Action == "delete" {
		for i := len(t.Plan) - 1; i >= 0; i-- {
			item := &t.Plan[i]
			if item.Deleted {
				continue
			}
			current, err := source.Stat(ctx, item.Path)
			if errors.Is(err, ErrMissing) {
				item.Deleted = true
				continue
			}
			if err != nil {
				return err
			}
			if item.Kind != "folder" && (current.Size != item.Size || current.Modified != item.Modified) {
				return errors.New("来源已变化，停止删除")
			}
			if err = source.Delete(ctx, item.Path, item.Kind == "folder"); err != nil {
				return err
			}
			item.Deleted = true
			if err = e.save(ctx, t, "deleting_source"); err != nil {
				return err
			}
		}
		return e.save(ctx, t, "completed")
	}
	target, err := e.open(ctx, t.Target)
	if err != nil {
		return err
	}
	defer target.Close()
	if sameLocation(t.Source, t.Target) {
		sp, _ := clean(t.Source.Path)
		tp, _ := clean(t.Target.Path)
		if t.Action == "cut" && sp == tp {
			return errors.New("来源与目标目录相同")
		}
		for _, item := range t.Plan {
			if item.Kind == "folder" && (tp == item.Path || strings.HasPrefix(tp, item.Path+"/")) {
				return errors.New("不能复制到自身或下级目录")
			}
		}
	}
	if origin, ok := source.(*Library); ok {
		allMedia := true
		for _, entry := range t.Entries {
			if !media(entry) {
				allMedia = false
			}
		}
		if dest, ok := target.(*Library); ok && origin.c.URL == dest.c.URL && origin.c.Settings["source_id"] == dest.c.Settings["source_id"] && (t.Source.Path != "" || allMedia) {
			return e.libraryReferences(ctx, t, dest)
		}
	}
	cache, err := e.Store.Cache(t.ID)
	if err != nil {
		return err
	}
	folders := map[string]string{"": t.Target.Path}
	for i := range t.Plan {
		item := &t.Plan[i]
		if item.Committed {
			if item.Kind == "folder" {
				folders[join(item.Relative, item.Name)] = item.Target
			}
			continue
		}
		if item.Skipped {
			continue
		}
		parent, ok := folders[item.Relative]
		if !ok {
			item.Skipped = true
			t.Skipped++
			continue
		}
		if _, ok := target.(*Library); ok && item.Kind != "folder" && !media(item.Entry) {
			item.Skipped = true
			t.Skipped++
			if err = e.save(ctx, t, "copying"); err != nil {
				return err
			}
			continue
		}
		if item.Target == "" {
			dest, skip, err := unique(ctx, target, parent, item.Name, t.Conflict)
			if err != nil {
				return err
			}
			if skip {
				item.Skipped = true
				t.Skipped++
				if err = e.save(ctx, t, "copying"); err != nil {
					return err
				}
				continue
			}
			item.Target = dest
			if err = e.save(ctx, t, "copying"); err != nil {
				return err
			}
		}
		if item.Kind == "folder" {
			if lib, ok := target.(*Library); ok {
				err = lib.Mkdir(ctx, item.Target)
				if err == nil {
					item.Target = lib.actual(item.Target)
				}
			} else if _, err = target.Stat(ctx, item.Target); errors.Is(err, ErrMissing) {
				err = target.Mkdir(ctx, item.Target)
			}
			if err != nil {
				return err
			}
			item.Committed = true
			folders[join(item.Relative, item.Name)] = item.Target
			if err = e.save(ctx, t, "copying"); err != nil {
				return err
			}
			continue
		}
		payload := filepath.Join(cache, fmt.Sprintf("file-%d", i))
		if _, err = os.Stat(payload); item.SHA == "" || err != nil {
			if err = spaceCheck(cache, item.Size*3+32<<20); err != nil {
				return err
			}
			if err = e.save(ctx, t, "preparing"); err != nil {
				return err
			}
			r, err := source.Read(ctx, item.Path)
			if err != nil {
				return err
			}
			f, err := os.OpenFile(payload+".part", os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0600)
			if err != nil {
				r.Close()
				return err
			}
			_, err = io.Copy(f, io.LimitReader(&contextReader{ctx, r}, item.Size+1))
			r.Close()
			if err == nil {
				err = f.Sync()
			}
			f.Close()
			if err != nil {
				return err
			}
			hash, n, err := hashFile(payload + ".part")
			if err != nil {
				return err
			}
			if item.Size >= 0 && n != item.Size {
				return errors.New("来源长度已变化")
			}
			if err = os.Rename(payload+".part", payload); err != nil {
				return err
			}
			item.SHA = hash
			if err = e.save(ctx, t, "copying"); err != nil {
				return err
			}
		}
		if lib, ok := target.(*Library); ok {
			item.Target, err = lib.Import(ctx, payload, parent, path.Base(item.Target), t, item, func(status string) error { return e.save(ctx, t, status) })
			if err != nil {
				return err
			}
			item.Committed = true
			if err = e.save(ctx, t, "copying"); err != nil {
				return err
			}
			continue
		}
		if item.CommitStarted {
			if actual, err := digestProvider(ctx, target, item.Target); err == nil && actual == item.SHA {
				item.Committed = true
				if err = e.save(ctx, t, "copying"); err != nil {
					return err
				}
				continue
			}
		}
		if item.Temporary == "" {
			item.Temporary = join(parent, ".imagefind-"+t.ID+fmt.Sprintf("-%d.part", i))
			if err = e.save(ctx, t, "copying"); err != nil {
				return err
			}
		}
		f, err := os.Open(payload)
		if err != nil {
			return err
		}
		err = target.Write(ctx, item.Temporary, f, item.Size)
		f.Close()
		if err != nil {
			return err
		}
		if err = e.save(ctx, t, "verifying"); err != nil {
			return err
		}
		actual, err := digestProvider(ctx, target, item.Temporary)
		if err != nil {
			return err
		}
		if actual != item.SHA {
			return errors.New("目标内容校验失败，来源保留")
		}
		item.CommitStarted = true
		if err = e.save(ctx, t, "committing"); err != nil {
			return err
		}
		if err = target.Commit(ctx, item.Temporary, item.Target); err != nil {
			return err
		}
		item.Committed = true
		t.Done += item.Size
		if err = e.save(ctx, t, "copying"); err != nil {
			return err
		}
		_ = os.Remove(payload)
	}
	if t.Action == "cut" {
		if archive, ok := source.(*ArchiveProvider); ok {
			if err = archive.CommitCut(ctx, t, target, func() error { return e.save(ctx, t, "archive_rebuilding") }); err != nil {
				return err
			}
		} else {
			for i := len(t.Plan) - 1; i >= 0; i-- {
				item := &t.Plan[i]
				if !item.Committed || item.Skipped || item.Deleted {
					continue
				}
				if err = e.save(ctx, t, "verifying"); err != nil {
					return err
				}
				_, err = source.Stat(ctx, item.Path)
				if errors.Is(err, ErrMissing) {
					item.Deleted = true
					continue
				}
				if err != nil {
					return err
				}
				if item.Kind == "folder" {
					rows, err := source.List(ctx, item.Path)
					if err != nil {
						return err
					}
					if len(rows) > 0 {
						continue
					}
				} else {
					if lib, ok := target.(*Library); ok {
						if err = lib.Verify(ctx, item); err != nil {
							return err
						}
					}
					for _, check := range []struct {
						p    Provider
						path string
					}{{source, item.Path}, {target, item.Target}} {
						actual, err := digestProvider(ctx, check.p, check.path)
						if err != nil {
							return err
						}
						if actual != item.SHA {
							return errors.New("来源或目标已变化，停止源删除")
						}
					}
				}
				if err = e.save(ctx, t, "deleting_source"); err != nil {
					return err
				}
				if err = source.Delete(ctx, item.Path, item.Kind == "folder"); err != nil {
					return err
				}
				item.Deleted = true
				if err = e.save(ctx, t, "deleting_source"); err != nil {
					return err
				}
			}
		}
	}
	t.Done = t.Size
	return e.save(ctx, t, "completed")
}
func sameLocation(a, b Location) bool {
	return a.Kind == b.Kind && a.Root == b.Root && a.Connection == b.Connection && a.Archive == b.Archive
}
func digestProvider(ctx context.Context, p Provider, path string) (string, error) {
	r, e := p.Read(ctx, path)
	if e != nil {
		return "", e
	}
	defer r.Close()
	h, _, e := hashReader(&contextReader{ctx, r})
	return h, e
}
func sortEntries(rows []Entry, field string, descending bool) {
	sort.SliceStable(rows, func(i, j int) bool {
		a, b := rows[i], rows[j]
		if (a.Kind == "folder") != (b.Kind == "folder") {
			return a.Kind == "folder"
		}
		n := strings.Compare(strings.ToLower(a.Name), strings.ToLower(b.Name))
		switch field {
		case "size":
			if a.Size < b.Size {
				n = -1
			} else if a.Size > b.Size {
				n = 1
			}
		case "modified":
			if a.Modified < b.Modified {
				n = -1
			} else if a.Modified > b.Modified {
				n = 1
			}
		case "type":
			n = strings.Compare(a.Kind, b.Kind)
		}
		if descending {
			return n > 0
		}
		return n < 0
	})
}
func redactError(err error) string {
	msg := err.Error()
	msg = errorURL.ReplaceAllString(msg, "[远程地址]")
	if len(msg) > 500 {
		msg = msg[:500]
	}
	return msg
}

var errorURL = regexp.MustCompile(`(?i)(?:https?|sftp|smb)://[^\s"<>]+`)

func (e *Engine) open(ctx context.Context, l Location) (Provider, error) {
	if e.OpenProvider != nil {
		return e.OpenProvider(ctx, l)
	}
	return e.Factory.Open(ctx, l)
}

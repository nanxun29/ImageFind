package transfer

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path"
	"path/filepath"
	"strconv"
	"strings"
)

const ChunkSize int64 = 8 << 20

type UploadFile struct {
	Path      string         `json:"path"`
	Size      int64          `json:"size"`
	SHA       string         `json:"sha256"`
	Directory bool           `json:"directory,omitempty"`
	Parts     map[int]string `json:"parts"`
}
type Upload struct {
	ID       string       `json:"id"`
	Files    []UploadFile `json:"files"`
	Target   Location     `json:"target"`
	Conflict string       `json:"conflict"`
	Created  int64        `json:"created_at"`
	TaskID   string       `json:"task_id,omitempty"`
}

func (s *Server) upload(id string) (Upload, error) {
	var u Upload
	if !validID(id) {
		return u, errors.New("无效上传会话")
	}
	var b string
	e := s.Store.DB.QueryRow("SELECT payload FROM uploads WHERE id=?", id).Scan(&b)
	if e == nil {
		e = json.Unmarshal([]byte(b), &u)
	}
	return u, e
}
func (s *Server) saveUpload(u Upload) error {
	b, e := json.Marshal(u)
	if e != nil {
		return e
	}
	_, e = s.Store.DB.Exec("INSERT INTO uploads VALUES(?,?) ON CONFLICT(id) DO UPDATE SET payload=excluded.payload", u.ID, string(b))
	return e
}
func (s *Server) uploads(w http.ResponseWriter, r *http.Request) {
	rows, e := s.Store.DB.Query("SELECT payload FROM uploads ORDER BY rowid DESC")
	if e != nil {
		fail(w, 500, e)
		return
	}
	defer rows.Close()
	out := []Upload{}
	for rows.Next() {
		var b string
		var u Upload
		if e = rows.Scan(&b); e != nil {
			fail(w, 500, e)
			return
		}
		if json.Unmarshal([]byte(b), &u) == nil {
			out = append(out, u)
		}
	}
	respond(w, 200, out)
}
func (s *Server) createUpload(w http.ResponseWriter, r *http.Request) {
	var u Upload
	if e := decode(w, r, &u); e != nil {
		fail(w, 400, e)
		return
	}
	if len(u.Files) == 0 || len(u.Files) > 10000 {
		fail(w, 400, errors.New("请选择 1 到 10000 个文件"))
		return
	}
	var e error
	u.Target, e = s.Factory.Snapshot(u.Target)
	if e != nil {
		fail(w, 400, e)
		return
	}
	if u.Target.Kind == "archive" || u.Target.Kind == "staged" {
		fail(w, 400, errors.New("目标不支持上传"))
		return
	}
	seen := map[string]bool{}
	var needed int64
	for i := range u.Files {
		f := &u.Files[i]
		p, err := clean(f.Path)
		if err != nil || p == "" || seen[p] || f.Size < 0 {
			fail(w, 400, errors.New("上传清单包含无效或重复路径"))
			return
		}
		if !f.Directory && (len(f.SHA) != 64 || strings.ContainsAny(f.SHA, "/\\")) {
			fail(w, 400, errors.New("需要完整文件 SHA-256"))
			return
		}
		f.Path = p
		seen[p] = true
		f.Parts = map[int]string{}
		needed += f.Size
		if needed < 0 {
			fail(w, 400, errors.New("上传大小超限"))
			return
		}
	}
	if e = spaceCheck(s.Store.Dir, needed*3+32<<20); e != nil {
		fail(w, 400, e)
		return
	}
	u.ID = ID()
	u.TaskID = ""
	u.Created = now()
	if u.Conflict == "" {
		u.Conflict = "rename"
	}
	if u.Conflict != "skip" && u.Conflict != "rename" {
		fail(w, 400, errors.New("无效同名策略"))
		return
	}
	if e = s.saveUpload(u); e != nil {
		fail(w, 500, e)
		return
	}
	respond(w, 201, map[string]any{"upload": u, "chunk_size": ChunkSize})
}
func (s *Server) uploadChunk(w http.ResponseWriter, r *http.Request) {
	s.uploadMu.Lock()
	defer s.uploadMu.Unlock()
	u, e := s.upload(r.PathValue("id"))
	if e != nil {
		fail(w, 404, e)
		return
	}
	if u.TaskID != "" {
		fail(w, 409, errors.New("上传已提交"))
		return
	}
	index, e := strconv.Atoi(r.PathValue("index"))
	part, x := strconv.Atoi(r.PathValue("part"))
	if e != nil || x != nil || index < 0 || index >= len(u.Files) || part < 0 {
		fail(w, 400, errors.New("无效分块"))
		return
	}
	f := &u.Files[index]
	expected := min(ChunkSize, f.Size-int64(part)*ChunkSize)
	if expected <= 0 || f.Directory || r.ContentLength != expected {
		fail(w, 400, errors.New("分块长度不符"))
		return
	}
	want := r.Header.Get("X-Chunk-SHA256")
	if len(want) != 64 {
		fail(w, 400, errors.New("缺少分块校验值"))
		return
	}
	dir := filepath.Join(s.Store.Dir, "uploads", u.ID, "chunks", strconv.Itoa(index))
	if e = os.MkdirAll(dir, 0700); e != nil {
		fail(w, 500, e)
		return
	}
	dest := filepath.Join(dir, strconv.Itoa(part))
	temp := dest + ".writing"
	out, e := os.OpenFile(temp, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0600)
	if e != nil {
		fail(w, 500, e)
		return
	}
	h, n, e := hashReader(io.TeeReader(io.LimitReader(r.Body, expected+1), out))
	if e == nil {
		e = out.Sync()
	}
	out.Close()
	if e != nil || n != expected || h != want {
		os.Remove(temp)
		fail(w, 400, errors.New("分块校验失败，请重试"))
		return
	}
	if previous := f.Parts[part]; previous != "" && previous != h {
		os.Remove(temp)
		fail(w, 409, errors.New("相同分块内容已变化，请创建新的上传会话"))
		return
	}
	if e = os.Rename(temp, dest); e != nil {
		fail(w, 500, e)
		return
	}
	f.Parts[part] = h
	if e = s.saveUpload(u); e != nil {
		fail(w, 500, e)
		return
	}
	respond(w, 200, map[string]any{"part": part, "sha256": h})
}
func (s *Server) completeUpload(w http.ResponseWriter, r *http.Request) {
	s.uploadMu.Lock()
	defer s.uploadMu.Unlock()
	u, e := s.upload(r.PathValue("id"))
	if e != nil {
		fail(w, 404, e)
		return
	}
	if u.TaskID != "" {
		respond(w, 200, map[string]string{"task_id": u.TaskID})
		return
	}
	base := filepath.Join(s.Store.Dir, "uploads", u.ID)
	files := filepath.Join(base, "files")
	if e = os.MkdirAll(files, 0700); e != nil {
		fail(w, 500, e)
		return
	}
	for i, f := range u.Files {
		dest := filepath.Join(files, filepath.FromSlash(f.Path))
		if f.Directory {
			if e = os.MkdirAll(dest, 0755); e != nil {
				fail(w, 400, e)
				return
			}
			continue
		}
		if e = os.MkdirAll(filepath.Dir(dest), 0755); e != nil {
			fail(w, 400, e)
			return
		}
		out, e := os.OpenFile(dest+".part", os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0600)
		if e != nil {
			fail(w, 500, e)
			return
		}
		var n int64
		for part := 0; int64(part)*ChunkSize < f.Size; part++ {
			if f.Parts[part] == "" {
				out.Close()
				fail(w, 409, errors.New("仍有未上传的分块"))
				return
			}
			chunk := filepath.Join(base, "chunks", strconv.Itoa(i), strconv.Itoa(part))
			in, err := os.Open(chunk)
			if err != nil {
				out.Close()
				fail(w, 409, errors.New("分块暂存已丢失，请重新上传"))
				return
			}
			actual, _, err := hashFile(chunk)
			if err != nil || actual != f.Parts[part] {
				in.Close()
				out.Close()
				fail(w, 409, errors.New("分块暂存校验失败"))
				return
			}
			copied, err := io.Copy(out, &contextReader{r.Context(), in})
			in.Close()
			n += copied
			if err != nil {
				out.Close()
				fail(w, 400, err)
				return
			}
		}
		e = out.Sync()
		out.Close()
		if e != nil {
			fail(w, 500, e)
			return
		}
		h, _, e := hashFile(dest + ".part")
		if e != nil || n != f.Size || h != f.SHA {
			fail(w, 409, errors.New("完整文件校验失败，请重新选择原文件"))
			return
		}
		if e = os.Rename(dest+".part", dest); e != nil {
			fail(w, 500, e)
			return
		}
	}
	local, e := OpenLocal(files)
	if e != nil {
		fail(w, 500, e)
		return
	}
	entries, e := local.List(r.Context(), "")
	local.Close()
	if e != nil {
		fail(w, 500, e)
		return
	}
	task, e := s.Engine.Add(Task{Action: "copy", RequestID: "upload:" + u.ID, Source: Location{Kind: "staged", Root: u.ID}, Target: u.Target, Entries: entries, Conflict: u.Conflict, Name: "浏览器上传"})
	if e != nil {
		fail(w, 400, e)
		return
	}
	u.TaskID = task.ID
	if e = s.saveUpload(u); e != nil {
		fail(w, 500, e)
		return
	}
	respond(w, 202, map[string]string{"task_id": task.ID})
}
func (s *Server) cancelUpload(w http.ResponseWriter, r *http.Request) {
	s.uploadMu.Lock()
	defer s.uploadMu.Unlock()
	u, e := s.upload(r.PathValue("id"))
	if e != nil {
		fail(w, 404, e)
		return
	}
	if u.TaskID != "" {
		t, e := s.Store.Task(u.TaskID)
		if e != nil || !terminal(t.Status) {
			fail(w, 409, errors.New("请先停止并处理关联任务"))
			return
		}
	}
	if e = os.RemoveAll(filepath.Join(s.Store.Dir, "uploads", u.ID)); e != nil {
		fail(w, 500, e)
		return
	}
	_, e = s.Store.DB.Exec("DELETE FROM uploads WHERE id=?", u.ID)
	if e != nil {
		fail(w, 500, e)
		return
	}
	respond(w, 200, map[string]bool{"ok": true})
}

var _ = fmt.Sprint
var _ = path.Clean
var _ = context.Background

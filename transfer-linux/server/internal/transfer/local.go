package transfer

import (
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"strings"
)

func clean(p string) (string, error) {
	p = strings.ReplaceAll(p, "\\", "/")
	for _, part := range strings.Split(p, "/") {
		if part == ".." || strings.ContainsRune(part, 0) {
			return "", errors.New("路径越界")
		}
	}
	return strings.TrimPrefix(path.Clean("/"+p), "/"), nil
}
func join(p, n string) string { return path.Join(p, n) }
func kind(name string) string {
	switch strings.ToLower(path.Ext(name)) {
	case ".jpg", ".jpeg", ".png", ".webp", ".gif", ".bmp", ".tif", ".tiff", ".heic", ".heif":
		return "image"
	case ".mp4", ".mkv", ".mov", ".avi", ".webm", ".m4v", ".ts", ".mpeg", ".mpg", ".3gp", ".wmv", ".flv", ".mts", ".m2ts":
		return "video"
	case ".zip", ".7z", ".rar":
		return "archive"
	}
	return "file"
}
func media(e Entry) bool { return e.Kind == "image" || e.Kind == "video" }
func validateName(n string) error {
	if n == "" || n == "." || n == ".." || strings.ContainsAny(n, "/\\\x00") {
		return errors.New("无效文件名")
	}
	return nil
}

type Local struct{ root *os.Root }

func OpenLocal(dir string) (*Local, error) { r, e := os.OpenRoot(dir); return &Local{r}, e }
func (l *Local) safe(p string) (string, error) {
	p, e := clean(p)
	if e != nil {
		return "", e
	}
	if p == "" {
		return ".", nil
	}
	prefix := ""
	for _, part := range strings.Split(p, "/") {
		prefix = join(prefix, part)
		s, e := l.root.Lstat(prefix)
		if os.IsNotExist(e) {
			break
		}
		if e != nil {
			return "", e
		}
		if s.Mode()&os.ModeSymlink != 0 {
			return "", errors.New("不处理符号链接")
		}
	}
	return p, nil
}
func entry(p string, s fs.FileInfo) Entry {
	k := kind(s.Name())
	if s.IsDir() {
		k = "folder"
	}
	return Entry{Name: s.Name(), Path: p, Kind: k, Size: s.Size(), Modified: s.ModTime().UnixMilli()}
}
func (l *Local) List(ctx context.Context, p string) ([]Entry, error) {
	p, e := l.safe(p)
	if e != nil {
		return nil, e
	}
	f, e := l.root.Open(p)
	if e != nil {
		return nil, e
	}
	defer f.Close()
	rows, e := f.ReadDir(-1)
	if e != nil {
		return nil, e
	}
	out := []Entry{}
	for _, r := range rows {
		if e = ctx.Err(); e != nil {
			return nil, e
		}
		s, e := r.Info()
		if e != nil {
			return nil, e
		}
		if !s.IsDir() && !s.Mode().IsRegular() {
			continue
		}
		out = append(out, entry(join(func() string {
			if p == "." {
				return ""
			}
			return p
		}(), r.Name()), s))
	}
	return out, nil
}
func (l *Local) Stat(ctx context.Context, p string) (Entry, error) {
	p, e := l.safe(p)
	if e != nil {
		return Entry{}, e
	}
	s, e := l.root.Stat(p)
	if os.IsNotExist(e) {
		return Entry{}, ErrMissing
	}
	if e != nil {
		return Entry{}, e
	}
	if !s.IsDir() && !s.Mode().IsRegular() {
		return Entry{}, errors.New("不处理特殊文件")
	}
	return entry(p, s), nil
}
func (l *Local) Read(ctx context.Context, p string) (io.ReadCloser, error) {
	p, e := l.safe(p)
	if e != nil {
		return nil, e
	}
	f, e := l.root.Open(p)
	if e != nil {
		return nil, e
	}
	s, e := f.Stat()
	if e != nil || !s.Mode().IsRegular() {
		f.Close()
		return nil, errors.New("不是普通文件")
	}
	return f, nil
}
func (l *Local) Write(ctx context.Context, p string, r io.Reader, size int64) error {
	p, e := l.safe(p)
	if e != nil {
		return e
	}
	f, e := l.root.OpenFile(p, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0600)
	if e != nil {
		return e
	}
	defer f.Close()
	n, e := io.Copy(f, &contextReader{ctx, r})
	if e != nil {
		return e
	}
	if size >= 0 && size != n {
		return errors.New("写入长度不一致")
	}
	return f.Sync()
}
func (l *Local) Mkdir(ctx context.Context, p string) error {
	p, e := l.safe(p)
	if e != nil {
		return e
	}
	return l.root.Mkdir(p, 0755)
}
func (l *Local) Commit(ctx context.Context, from, to string) error {
	from, e := l.safe(from)
	if e != nil {
		return e
	}
	to, e = l.safe(to)
	if e != nil {
		return e
	}
	if e = l.root.Link(from, to); e != nil {
		return fmt.Errorf("提交失败，目标不允许覆盖：%w", e)
	}
	if e = syncLocalDirectory(l, path.Dir(to)); e != nil {
		return e
	}
	if e = l.root.Remove(from); e != nil {
		return e
	}
	return syncLocalDirectory(l, path.Dir(from))
}
func (l *Local) Rename(ctx context.Context, from, to string) error {
	s, e := l.Stat(ctx, from)
	if e != nil {
		return e
	}
	if s.Kind != "folder" {
		return l.Commit(ctx, from, to)
	}
	from, e = l.safe(from)
	if e != nil {
		return e
	}
	to, e = l.safe(to)
	if e != nil {
		return e
	}
	if _, e = l.root.Lstat(to); !os.IsNotExist(e) {
		return errors.New("目标已存在")
	}
	return renameDirectory(l.root, from, to)
}
func (l *Local) Delete(ctx context.Context, p string, dir bool) error {
	p, e := l.safe(p)
	if e != nil {
		return e
	}
	if p == "." {
		return errors.New("不能删除挂载根目录")
	}
	return l.root.Remove(p)
}
func (l *Local) Close() error { return l.root.Close() }

type contextReader struct {
	ctx context.Context
	r   io.Reader
}

func (r *contextReader) Read(p []byte) (int, error) {
	if e := r.ctx.Err(); e != nil {
		return 0, e
	}
	return r.r.Read(p)
}
func absoluteRoots(roots map[string]string) error {
	for id, p := range roots {
		if id == "" || !filepath.IsAbs(p) {
			return errors.New("挂载目录必须是绝对路径")
		}
		if _, e := os.Stat(p); e != nil {
			return fmt.Errorf("挂载目录 %s：%w", id, e)
		}
	}
	return nil
}

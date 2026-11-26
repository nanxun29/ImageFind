package transfer

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"golang.org/x/crypto/bcrypt"
	"io"
	"log"
	"mime"
	"net"
	"net/http"
	"net/url"
	"os"
	"path"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

type Config struct {
	DataDir, Addr, WebDir, AdminPasswordFile, SevenZip string
	Roots                                              map[string]string
}
type Server struct {
	Config       Config
	Store        *Store
	Factory      *Factory
	Engine       *Engine
	mux          *http.ServeMux
	loginMu      sync.Mutex
	attempts     map[string][]time.Time
	uploadMu     sync.Mutex
	connectionMu sync.Mutex
}

func NewServer(cfg Config) (*Server, error) {
	if err := absoluteRoots(cfg.Roots); err != nil {
		return nil, err
	}
	store, err := OpenStore(cfg.DataDir)
	if err != nil {
		return nil, err
	}
	if _, err = store.Get("admin-password"); err != nil {
		password, e := os.ReadFile(cfg.AdminPasswordFile)
		if e != nil {
			store.Close()
			return nil, errors.New("首次启动必须设置 TRANSFER_ADMIN_PASSWORD_FILE")
		}
		password = []byte(strings.TrimSpace(string(password)))
		if len(password) < 12 {
			store.Close()
			return nil, errors.New("管理员密码至少 12 个字符")
		}
		hash, e := bcrypt.GenerateFromPassword(password, 12)
		if e != nil {
			return nil, e
		}
		if e = store.Set("admin-password", hash); e != nil {
			return nil, e
		}
	}
	f := &Factory{Store: store, Roots: cfg.Roots, SevenZip: cfg.SevenZip}
	s := &Server{Config: cfg, Store: store, Factory: f, Engine: NewEngine(f), mux: http.NewServeMux(), attempts: map[string][]time.Time{}}
	s.routes()
	return s, nil
}
func (s *Server) Close() { s.Engine.Stop(); s.Store.Close() }
func (s *Server) Handler() http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Referrer-Policy", "same-origin")
		w.Header().Set("X-Frame-Options", "DENY")
		w.Header().Set("Cache-Control", "no-store")
		defer func() {
			if recovered := recover(); recovered != nil {
				log.Printf("request panic: %T", recovered)
				http.Error(w, "服务请求失败", 500)
			}
		}()
		s.mux.ServeHTTP(w, r)
	})
}
func (s *Server) protected(pattern string, h http.HandlerFunc) {
	s.mux.HandleFunc(pattern, func(w http.ResponseWriter, r *http.Request) {
		session, err := s.session(r)
		if err != nil {
			fail(w, 401, errors.New("请登录传输控制台"))
			return
		}
		if r.Method != "GET" && r.Method != "HEAD" {
			if r.Header.Get("X-CSRF-Token") != session.CSRF {
				fail(w, 403, errors.New("会话校验失败，请刷新页面"))
				return
			}
			if origin := r.Header.Get("Origin"); origin != "" {
				u, e := url.Parse(origin)
				if e != nil || u.Host != r.Host {
					fail(w, 403, errors.New("请求来源不符"))
					return
				}
			}
		}
		h(w, r)
	})
}
func respond(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}
func fail(w http.ResponseWriter, status int, err error) {
	var host *HostKeyError
	if errors.As(err, &host) {
		respond(w, 409, map[string]any{"error": "SSH 主机指纹尚未确认或已改变", "host_key": host.Fingerprint})
		return
	}
	respond(w, status, map[string]any{"error": redactError(err)})
}
func decode(w http.ResponseWriter, r *http.Request, v any) error {
	return json.NewDecoder(http.MaxBytesReader(w, r.Body, 4<<20)).Decode(v)
}

type session struct {
	CSRF    string `json:"csrf"`
	Expires int64  `json:"expires"`
}

func sessionKey(token string) string {
	sum := sha256.Sum256([]byte(token))
	return "session:" + hex.EncodeToString(sum[:])
}
func (s *Server) session(r *http.Request) (session, error) {
	var value session
	c, e := r.Cookie("transfer_session")
	if e != nil {
		return value, e
	}
	b, e := s.Store.Get(sessionKey(c.Value))
	if e != nil {
		return value, e
	}
	e = json.Unmarshal(b, &value)
	if value.Expires < now() {
		e = errors.New("会话过期")
	}
	return value, e
}
func (s *Server) routes() {
	s.mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, r *http.Request) {
		if err := s.Store.DB.PingContext(r.Context()); err != nil {
			fail(w, 503, err)
			return
		}
		respond(w, 200, map[string]any{"status": "ok", "version": Version})
	})
	s.mux.HandleFunc("POST /api/v1/auth/login", s.login)
	s.protected("GET /api/v1/auth/session", func(w http.ResponseWriter, r *http.Request) {
		v, _ := s.session(r)
		respond(w, 200, map[string]any{"csrf": v.CSRF, "version": Version})
	})
	s.protected("POST /api/v1/auth/logout", func(w http.ResponseWriter, r *http.Request) {
		c, _ := r.Cookie("transfer_session")
		_, e := s.Store.DB.Exec("DELETE FROM metadata WHERE key=?", sessionKey(c.Value))
		if e != nil {
			fail(w, 500, e)
			return
		}
		http.SetCookie(w, &http.Cookie{Name: "transfer_session", Path: "/", MaxAge: -1, HttpOnly: true, SameSite: http.SameSiteStrictMode})
		respond(w, 200, map[string]bool{"ok": true})
	})
	s.protected("POST /api/v1/auth/password", s.password)
	s.protected("GET /api/v1/locations", func(w http.ResponseWriter, r *http.Request) {
		roots := []map[string]string{}
		for id := range s.Config.Roots {
			roots = append(roots, map[string]string{"id": id, "name": id})
		}
		sort.Slice(roots, func(i, j int) bool { return roots[i]["id"] < roots[j]["id"] })
		cs, e := s.Store.Connections()
		if e != nil {
			fail(w, 500, e)
			return
		}
		respond(w, 200, map[string]any{"roots": roots, "connections": cs})
	})
	s.protected("POST /api/v1/connections", s.saveConnection)
	s.protected("DELETE /api/v1/connections/{id}", func(w http.ResponseWriter, r *http.Request) {
		_, e := s.Store.DB.Exec("DELETE FROM connections WHERE id=?", r.PathValue("id"))
		if e != nil {
			fail(w, 500, e)
			return
		}
		respond(w, 200, map[string]bool{"ok": true})
	})
	s.protected("POST /api/v1/connections/{id}/binding", s.bindLibrary)
	s.protected("GET /api/v1/connections/{id}/libraries", s.libraries)
	s.protected("GET /api/v1/entries", s.list)
	s.protected("GET /api/v1/files", s.file)
	s.protected("POST /api/v1/operations/inspect", s.inspect)
	s.protected("POST /api/v1/archives", s.openArchive)
	s.protected("POST /api/v1/archives/{id}/password", s.archivePassword)
	s.protected("GET /api/v1/tasks", func(w http.ResponseWriter, r *http.Request) {
		rows, e := s.Store.Tasks()
		if e != nil {
			fail(w, 500, e)
			return
		}
		respond(w, 200, publicTasks(rows))
	})
	s.protected("POST /api/v1/tasks", func(w http.ResponseWriter, r *http.Request) {
		var t Task
		if err := decode(w, r, &t); err != nil {
			fail(w, 400, err)
			return
		}
		if t.Source.Kind == "staged" {
			fail(w, 400, errors.New("无效来源"))
			return
		}
		t, err := s.Engine.Add(t)
		if err != nil {
			fail(w, 400, err)
			return
		}
		respond(w, 202, publicTasks([]Task{t})[0])
	})
	s.protected("POST /api/v1/tasks/{id}/{action}", func(w http.ResponseWriter, r *http.Request) {
		if err := s.Engine.Control(r.PathValue("id"), r.PathValue("action")); err != nil {
			fail(w, 409, err)
			return
		}
		respond(w, 200, map[string]bool{"ok": true})
	})
	s.protected("GET /api/v1/events", s.events)
	s.protected("POST /api/v1/uploads", s.createUpload)
	s.protected("GET /api/v1/uploads", s.uploads)
	s.protected("PUT /api/v1/uploads/{id}/files/{index}/chunks/{part}", s.uploadChunk)
	s.protected("POST /api/v1/uploads/{id}/complete", s.completeUpload)
	s.protected("DELETE /api/v1/uploads/{id}", s.cancelUpload)
	s.mux.HandleFunc("GET /", func(w http.ResponseWriter, r *http.Request) {
		if strings.HasPrefix(r.URL.Path, "/api/") {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Cache-Control", "no-cache")
		w.Header().Set("Content-Security-Policy", "default-src 'self'; script-src 'self' 'wasm-unsafe-eval'; img-src 'self' blob: data:; media-src 'self' blob:; style-src 'self' 'unsafe-inline'; object-src 'none'; frame-ancestors 'none'; base-uri 'self'")
		p := path.Clean(r.URL.Path)
		if p != "/" && !strings.Contains(path.Base(p), ".") {
			r.URL.Path = "/"
		}
		http.FileServer(http.Dir(s.Config.WebDir)).ServeHTTP(w, r)
	})
}
func (s *Server) login(w http.ResponseWriter, r *http.Request) {
	host, _, _ := net.SplitHostPort(r.RemoteAddr)
	s.loginMu.Lock()
	attempts := []time.Time{}
	for _, t := range s.attempts[host] {
		if time.Since(t) < 5*time.Minute {
			attempts = append(attempts, t)
		}
	}
	if len(attempts) >= 5 {
		s.loginMu.Unlock()
		fail(w, 429, errors.New("登录尝试过多，请稍后再试"))
		return
	}
	s.attempts[host] = append(attempts, time.Now())
	s.loginMu.Unlock()
	var body struct {
		Password string `json:"password"`
	}
	if e := decode(w, r, &body); e != nil {
		fail(w, 400, e)
		return
	}
	hash, e := s.Store.Get("admin-password")
	if e != nil || bcrypt.CompareHashAndPassword(hash, []byte(body.Password)) != nil {
		fail(w, 401, errors.New("密码错误"))
		return
	}
	token := ID() + ID()
	v := session{ID(), now() + int64((24*time.Hour)/time.Millisecond)}
	b, _ := json.Marshal(v)
	if e = s.Store.Set(sessionKey(token), b); e != nil {
		fail(w, 500, e)
		return
	}
	http.SetCookie(w, &http.Cookie{Name: "transfer_session", Value: token, Path: "/", HttpOnly: true, Secure: r.TLS != nil || r.Header.Get("X-Forwarded-Proto") == "https", SameSite: http.SameSiteStrictMode, MaxAge: 86400})
	respond(w, 200, map[string]any{"csrf": v.CSRF, "version": Version})
}
func (s *Server) password(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Old string `json:"old"`
		New string `json:"new"`
	}
	if e := decode(w, r, &body); e != nil {
		fail(w, 400, e)
		return
	}
	hash, _ := s.Store.Get("admin-password")
	if bcrypt.CompareHashAndPassword(hash, []byte(body.Old)) != nil || len(body.New) < 12 {
		fail(w, 400, errors.New("原密码错误或新密码少于 12 个字符"))
		return
	}
	hash, e := bcrypt.GenerateFromPassword([]byte(body.New), 12)
	if e == nil {
		e = s.Store.Set("admin-password", hash)
	}
	if e != nil {
		fail(w, 500, e)
		return
	}
	_, _ = s.Store.DB.Exec("DELETE FROM metadata WHERE key LIKE 'session:%'")
	respond(w, 200, map[string]bool{"ok": true})
}
func (s *Server) saveConnection(w http.ResponseWriter, r *http.Request) {
	var c Connection
	if e := decode(w, r, &c); e != nil {
		fail(w, 400, e)
		return
	}
	if e := ValidateConnection(c); e != nil {
		fail(w, 400, e)
		return
	}
	if c.ID == "" {
		c.ID = ID()
	} else if !validID(c.ID) {
		fail(w, 400, errors.New("无效连接 ID"))
		return
	}
	incoming := c.Secrets
	if old, x := s.Store.Connection(c.ID, true); x == nil && old.Type == c.Type && old.URL == c.URL && old.Username == c.Username {
		merged := map[string]string{}
		for k, v := range old.Secrets {
			merged[k] = v
		}
		for k, v := range incoming {
			if v == "" {
				delete(merged, k)
			} else {
				merged[k] = v
			}
		}
		if c.Type == "library" && incoming["password"] != "" {
			delete(merged, "session")
		}
		c.Secrets = merged
	} else {
		c.Settings = nil
		if incoming == nil {
			c.Secrets = map[string]string{}
		}
	}

	ctx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
	defer cancel()
	var p Provider
	var e error
	switch c.Type {
	case "webdav":
		p, e = OpenDAV(c)
	case "sftp":
		p, e = OpenSFTP(ctx, c)
	case "smb":
		p, e = OpenSMB(ctx, c)
	case "cloud139":
		p, e = OpenCloud(ctx, s.Store, c)
	case "library":
		p, e = OpenLibrary(ctx, s.Store, c)
	}
	if e != nil {
		fail(w, 400, e)
		return
	}
	defer p.Close()
	if lib, ok := p.(*Library); ok {
		_, e = lib.request(ctx, "GET", "direct-transfers/libraries", nil, true)
	} else {
		_, e = p.List(ctx, initialPath(c))
	}
	if e != nil {
		fail(w, 400, e)
		return
	}
	if cloud, ok := p.(*Cloud); ok {
		c.Username = cloud.account
	}
	if e = s.Store.SaveConnection(c); e != nil {
		fail(w, 500, e)
		return
	}
	c, _ = s.Store.Connection(c.ID, false)
	respond(w, 200, c)
}
func initialPath(c Connection) string {
	u, _ := url.Parse(c.URL)
	if c.Type == "sftp" {
		return strings.Trim(u.Path, "/")
	}
	if c.Type == "smb" {
		parts := strings.Split(strings.Trim(u.Path, "/"), "/")
		if len(parts) > 1 {
			return strings.Join(parts[1:], "/")
		}
	}
	return ""
}
func parseLocation(r *http.Request) (Location, error) {
	var l Location
	e := json.Unmarshal([]byte(r.URL.Query().Get("location")), &l)
	if l.Kind == "staged" {
		e = errors.New("无效位置")
	}
	return l, e
}
func (s *Server) list(w http.ResponseWriter, r *http.Request) {
	l, e := parseLocation(r)
	if e != nil {
		fail(w, 400, e)
		return
	}
	p, e := s.Factory.Open(r.Context(), l)
	if e != nil {
		fail(w, 400, e)
		return
	}
	defer p.Close()
	rows, e := p.List(r.Context(), l.Path)
	if e != nil {
		fail(w, 400, e)
		return
	}
	q := strings.ToLower(r.URL.Query().Get("q"))
	if r.URL.Query().Get("recursive") == "true" && q != "" {
		var walk func(string, int) error
		all := []Entry{}
		walk = func(dir string, depth int) error {
			if depth > 128 {
				return errors.New("目录层级过深")
			}
			children, err := p.List(r.Context(), dir)
			if err != nil {
				return err
			}
			for _, item := range children {
				if len(all) >= 10000 {
					return errors.New("搜索结果超过 10000 项，请缩小范围")
				}
				if strings.Contains(strings.ToLower(item.Name), q) {
					all = append(all, item)
				}
				if item.Kind == "folder" {
					if err = walk(item.Path, depth+1); err != nil {
						return err
					}
				}
			}
			return nil
		}
		e = walk(l.Path, 0)
		if e != nil {
			fail(w, 400, e)
			return
		}
		rows = all
	} else if q != "" {
		filtered := []Entry{}
		for _, item := range rows {
			if strings.Contains(strings.ToLower(item.Name), q) {
				filtered = append(filtered, item)
			}
		}
		rows = filtered
	}
	sortEntries(rows, r.URL.Query().Get("sort"), r.URL.Query().Get("desc") == "true")
	offset, _ := strconv.Atoi(r.URL.Query().Get("offset"))
	limit, _ := strconv.Atoi(r.URL.Query().Get("limit"))
	if limit <= 0 || limit > 1000 {
		limit = 200
	}
	if offset < 0 {
		offset = 0
	}
	total := len(rows)
	if offset > total {
		offset = total
	}
	end := min(offset+limit, total)
	caps := providerCapabilities(p, l.Path)
	if a, ok := p.(*ArchiveProvider); ok {
		caps = a.Capabilities()
	}
	respond(w, 200, map[string]any{"items": rows[offset:end], "total": total, "more": end < total, "capabilities": caps})
}
func (s *Server) file(w http.ResponseWriter, r *http.Request) {
	l, e := parseLocation(r)
	if e != nil {
		fail(w, 400, e)
		return
	}
	p, e := s.Factory.Open(r.Context(), l)
	if e != nil {
		fail(w, 400, e)
		return
	}
	defer p.Close()
	info, e := p.Stat(r.Context(), l.Path)
	if e != nil || info.Kind == "folder" {
		fail(w, 400, errors.New("无法读取该文件"))
		return
	}
	if r.URL.Query().Get("preview") == "true" && info.Kind == "image" {
		if e = s.previewImage(w, r, p, l.Path); e != nil {
			fail(w, 400, e)
		}
		return
	}
	f, e := p.Read(r.Context(), l.Path)
	if e != nil {
		fail(w, 400, e)
		return
	}
	defer f.Close()
	w.Header().Set("Content-Security-Policy", "sandbox; default-src 'none'; img-src 'self' data: blob:; media-src 'self' blob:; style-src 'unsafe-inline'")
	w.Header().Set("Content-Type", "application/octet-stream")
	if mimeType := mime.TypeByExtension(path.Ext(info.Name)); mimeType != "" && media(info) {
		w.Header().Set("Content-Type", mimeType)
	}
	disposition := "inline"
	if r.URL.Query().Get("download") == "true" || !media(info) {
		disposition = "attachment"
	}
	w.Header().Set("Content-Disposition", mime.FormatMediaType(disposition, map[string]string{"filename": info.Name}))
	if seeker, ok := f.(io.ReadSeeker); ok {
		http.ServeContent(w, r, info.Name, time.UnixMilli(info.Modified), seeker)
		return
	}
	serveStream(w, r, f, info.Size)
}
func publicTasks(rows []Task) []Task {
	out := make([]Task, len(rows))
	for i, t := range rows {
		summary := map[string]any{}
		for _, item := range t.Plan {
			for _, key := range []string{"media_status", "organization_status"} {
				v := str(item.Meta[key])
				if v != "" {
					old := str(summary[key])
					if old == "" || old == "completed" || v == "failed" {
						summary[key] = v
					}
				}
			}
		}
		t.Meta = summary
		t.Plan = append([]Item(nil), t.Plan...)
		for j := range t.Plan {
			t.Plan[j].Meta = nil
		}
		out[i] = t
	}
	return out
}

func (s *Server) events(w http.ResponseWriter, r *http.Request) {
	f, ok := w.(http.Flusher)
	if !ok {
		fail(w, 500, errors.New("不支持事件推送"))
		return
	}
	w.Header().Set("Content-Type", "text/event-stream")
	w.Header().Set("X-Accel-Buffering", "no")
	tick := time.NewTicker(time.Second)
	defer tick.Stop()
	for {
		rows, e := s.Store.Tasks()
		if e != nil {
			return
		}
		b, _ := json.Marshal(publicTasks(rows))
		if _, e = fmt.Fprintf(w, "data: %s\n\n", b); e != nil {
			return
		}
		f.Flush()
		select {
		case <-r.Context().Done():
			return
		case <-tick.C:
		}
		if _, e = s.session(r); e != nil {
			return
		}
	}
}
func (s *Server) inspect(w http.ResponseWriter, r *http.Request) {
	var t Task
	if e := decode(w, r, &t); e != nil {
		fail(w, 400, e)
		return
	}
	if t.Source.Kind == "staged" {
		fail(w, 400, errors.New("无效来源"))
		return
	}
	p, e := s.Factory.Open(r.Context(), t.Source)
	if e != nil {
		fail(w, 400, e)
		return
	}
	defer p.Close()
	items, e := s.Engine.enumerate(r.Context(), p, t.Entries)
	if e != nil {
		fail(w, 400, e)
		return
	}
	var files, folders, eligible int
	var size int64
	for _, item := range items {
		if item.Kind == "folder" {
			folders++
		} else {
			files++
			size += item.Size
			if media(item.Entry) {
				eligible++
			}
		}
	}
	respond(w, 200, map[string]any{"files": files, "folders": folders, "size": size, "media": eligible, "skipped": files - eligible})
}

package transfer

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
)

type Library struct {
	store              *Store
	c                  Connection
	session            map[string]any
	client             *http.Client
	mu                 sync.Mutex
	virtualDirectories map[string]string
}

func OpenLibrary(ctx context.Context, store *Store, c Connection) (*Library, error) {
	l := &Library{store: store, c: c, session: map[string]any{}, client: &http.Client{CheckRedirect: noRedirect}, virtualDirectories: map[string]string{}}
	if c.Secrets["session"] != "" {
		if e := json.Unmarshal([]byte(c.Secrets["session"]), &l.session); e != nil {
			return nil, e
		}
	}
	if str(l.session["session_token"]) == "" {
		if c.Secrets["password"] == "" {
			return nil, errors.New("请填写媒体库管理员密码")
		}
		v, e := l.request(ctx, "POST", "auth/device/login", map[string]any{"password": c.Secrets["password"], "remember_device": true}, false)
		if e != nil {
			return nil, e
		}
		l.session = object(v)
		if str(l.session["session_token"]) == "" {
			return nil, errors.New("媒体库登录返回无效会话")
		}
		raw, _ := json.Marshal(l.session)
		c.Secrets["session"] = string(raw)
		delete(c.Secrets, "password")
		l.c = c
	}
	return l, nil
}
func (l *Library) request(ctx context.Context, method, p string, body any, retry bool) (any, error) {
	timeout := 60 * time.Second
	if strings.HasSuffix(p, "/verify-content") {
		timeout = 30 * time.Minute
	}
	ctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	var rbody io.Reader
	if body != nil {
		rbody = bytes.NewReader(jsonBytes(body))
	}
	address := strings.TrimRight(l.c.URL, "/") + "/api/v1/" + p
	r, e := http.NewRequestWithContext(ctx, method, address, rbody)
	if e != nil {
		return nil, e
	}
	r.Header.Set("Content-Type", "application/json")
	r.Header.Set("Cookie", "imagefind_session="+str(l.session["session_token"]))
	r.Header.Set("X-CSRF-Token", str(l.session["csrf_token"]))
	resp, e := l.client.Do(r)
	if e != nil {
		return nil, e
	}
	defer resp.Body.Close()
	if resp.StatusCode == 401 && retry && str(l.session["refresh_token"]) != "" {
		l.store.mu.Lock()
		defer l.store.mu.Unlock()
		if l.c.persisted {
			latest, x := l.store.Connection(l.c.ID, true)
			if x != nil || latest.Identity != l.c.Identity {
				return nil, errors.New("媒体库连接已变化")
			}
			current := map[string]any{}
			_ = json.Unmarshal([]byte(latest.Secrets["session"]), &current)
			if str(current["session_token"]) != "" && current["session_token"] != l.session["session_token"] {
				l.session = current
				return l.request(ctx, method, p, body, false)
			}
		}
		if str(l.session["refresh_request_id"]) == "" {
			l.session["refresh_request_id"] = ID()
			l.c.Secrets["session"] = string(jsonBytes(l.session))
			if l.c.persisted {
				if err := l.store.UpdateSecrets(l.c); err != nil {
					return nil, err
				}
			}
		}
		v, e := l.request(ctx, "POST", "auth/device/refresh", map[string]any{"refresh_token": l.session["refresh_token"], "request_id": l.session["refresh_request_id"]}, false)
		if e != nil {
			return nil, errors.New("媒体库登录失效，请重新连接")
		}
		l.session = object(v)
		raw, _ := json.Marshal(l.session)
		l.c.Secrets["session"] = string(raw)
		if l.c.persisted {
			if e = l.store.UpdateSecrets(l.c); e != nil {
				return nil, e
			}
		}
		return l.request(ctx, method, p, body, false)
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		var detail struct {
			Detail string `json:"detail"`
		}
		_ = json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&detail)
		if detail.Detail != "" {
			return nil, fmt.Errorf("媒体库 HTTP %d：%s", resp.StatusCode, detail.Detail)
		}
		return nil, fmt.Errorf("媒体库请求失败：HTTP %d", resp.StatusCode)
	}
	if resp.StatusCode == 204 {
		return map[string]any{}, nil
	}
	var v any
	e = json.NewDecoder(io.LimitReader(resp.Body, 32<<20)).Decode(&v)
	return v, e
}
func (l *Library) call(ctx context.Context, method, p string, v any) (map[string]any, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	out, e := l.request(ctx, method, p, v, true)
	return object(out), e
}
func libParts(p string) (cid, pid string) {
	parts := strings.Split(strings.Trim(p, "/"), "/")
	if len(parts) > 0 {
		cid = parts[0]
	}
	if len(parts) > 1 {
		pid = parts[len(parts)-1]
	}
	return
}
func mediaID(p string) string {
	_, tail := libParts(p)
	tail = strings.TrimPrefix(tail, "@")
	if _, id, ok := strings.Cut(tail, "~"); ok {
		return id
	}
	return tail
}
func libNode(p string) string {
	_, tail := libParts(p)
	tail = strings.TrimPrefix(tail, "@")
	id, _, _ := strings.Cut(tail, "~")
	return id
}
func (l *Library) List(ctx context.Context, p string) ([]Entry, error) {
	cid, pid := libParts(p)
	query := url.Values{"source_id": {l.c.Settings["source_id"]}, "media_type": {"all"}, "limit": {"100"}}
	if cid != "" {
		query.Set("collection_id", cid)
	}
	if pid != "" {
		query.Set("parent_id", pid)
	}
	rows := []Entry{}
	offset := int64(0)
	for {
		query.Set("offset", strconv.FormatInt(offset, 10))
		m, e := l.call(ctx, "GET", "direct-transfers/catalog/directory?"+query.Encode(), nil)
		if e != nil {
			return nil, e
		}
		for _, raw := range slice(m["items"]) {
			v := object(raw)
			k := str(v["kind"])
			id := str(v["id"])
			if str(v["item_id"]) != "" {
				id = str(v["item_id"])
			}
			location := ""
			switch k {
			case "collection":
				k = "folder"
				location = str(v["collection_id"])
				if location == "" {
					location = id
				}
			case "group", "folder":
				k = "folder"
				location = join(cid, id)
			default:
				video := str(v["video_id"])
				if video == "" {
					video = str(v["id"])
				}
				scope := cid
				if scope == "" {
					scope = "_"
				}
				location = join(scope, "@"+id+"~"+video)
				if k != "image" && k != "video" {
					k = str(v["media_type"])
					if k == "" {
						k = "video"
					}
				}
			}
			size := number(v["size_bytes"])
			if size == 0 {
				size = number(v["size"])
			}
			rows = append(rows, Entry{Name: str(v["name"]), Path: location, Kind: k, Size: size})
		}
		if m["more"] != true {
			break
		}
		next := number(m["next_offset"])
		if next <= offset {
			return nil, errors.New("媒体库分页无进展")
		}
		offset = next
	}
	return rows, nil
}
func (l *Library) Stat(ctx context.Context, p string) (Entry, error) {
	if p == "" {
		return Entry{Kind: "folder"}, nil
	}
	cid, pid := libParts(p)
	if strings.HasPrefix(pid, "@") {
		v, e := l.call(ctx, "GET", "media/"+url.PathEscape(mediaID(p)), nil)
		if e != nil {
			return Entry{}, e
		}
		return Entry{Name: str(v["title"]), Path: p, Kind: str(v["media_type"]), Size: number(v["size_bytes"])}, nil
	}
	if pid == "" {
		v, e := l.call(ctx, "GET", "collections/"+url.PathEscape(cid)+"?summary_only=true", nil)
		if e != nil {
			return Entry{}, e
		}
		return Entry{Name: str(v["name"]), Path: p, Kind: "folder"}, nil
	}
	query := url.Values{"source_id": {l.c.Settings["source_id"]}, "collection_id": {cid}, "parent_id": {pid}, "limit": {"1"}}
	_, err := l.call(ctx, "GET", "direct-transfers/catalog/directory?"+query.Encode(), nil)
	if err != nil {
		return Entry{}, err
	}
	return Entry{Name: pid, Path: p, Kind: "folder"}, nil
}
func (l *Library) Read(ctx context.Context, p string) (io.ReadCloser, error) {
	return l.read(ctx, p, true)
}
func (l *Library) read(ctx context.Context, p string, retry bool) (io.ReadCloser, error) {
	id := mediaID(p)
	if id == "" {
		return nil, ErrMissing
	}
	req, e := http.NewRequestWithContext(ctx, "GET", strings.TrimRight(l.c.URL, "/")+"/api/v1/media/"+url.PathEscape(id)+"/download", nil)
	if e != nil {
		return nil, e
	}
	l.mu.Lock()
	token := str(l.session["session_token"])
	l.mu.Unlock()
	req.Header.Set("Cookie", "imagefind_session="+token)
	resp, e := l.client.Do(req)
	if e != nil {
		return nil, e
	}
	if resp.StatusCode != 200 {
		resp.Body.Close()
		if resp.StatusCode == 401 && retry {
			if _, e = l.call(ctx, "GET", "media/"+url.PathEscape(id), nil); e != nil {
				return nil, e
			}
			return l.read(ctx, p, false)
		}
		return nil, fmt.Errorf("下载媒体原件失败：HTTP %d", resp.StatusCode)
	}
	return resp.Body, nil
}
func (l *Library) Write(context.Context, string, io.Reader, int64) error { return ErrReadOnly }
func (l *Library) Mkdir(ctx context.Context, p string) error {
	parent, name := path.Dir(p), path.Base(p)
	parent = l.actual(parent)
	cid, pid := "", ""
	if parent != "." {
		cid, pid = libParts(parent)
	}
	result, err := l.call(ctx, "POST", "direct-transfers/catalog/directories", map[string]any{"source_id": l.c.Settings["source_id"], "collection_id": nullable(cid), "parent_id": nullable(pid), "paths": []string{name}})
	if err != nil {
		return err
	}
	resolved := object(object(result["directories"])[name])
	actual := str(resolved["collection_id"])
	if actual == "" {
		return errors.New("媒体库目录解析未返回合集标识")
	}
	if group := str(resolved["parent_id"]); group != "" {
		actual = join(actual, group)
	}
	l.virtualDirectories[p] = actual
	return nil
}

// Map newly-created display paths to server-issued group IDs for this operation.
func (l *Library) actual(p string) string {
	if v := l.virtualDirectories[p]; v != "" {
		return v
	}
	return p
}
func (l *Library) Commit(context.Context, string, string) error { return ErrReadOnly }
func (l *Library) Rename(ctx context.Context, from, to string) error {
	cid, pid := libParts(from)
	endpoint := "collections/" + cid
	body := map[string]any{"name": path.Base(to)}
	if strings.HasPrefix(pid, "@") {
		endpoint = "videos/" + mediaID(from) + "/metadata"
		body = map[string]any{"title": path.Base(to)}
	} else if pid != "" {
		endpoint += "/groups/" + pid
	}
	_, e := l.call(ctx, "PATCH", endpoint, body)
	return e
}
func (l *Library) Delete(ctx context.Context, p string, dir bool) error {
	cid, pid := libParts(p)
	endpoint := "collections/" + cid
	if strings.HasPrefix(pid, "@") {
		if cid == "_" || cid == "" {
			return errors.New("未归类媒体不支持从此处删除原文件")
		}
		endpoint += "/videos/" + mediaID(p)
	} else if pid != "" {
		endpoint += "/groups/" + pid
	}
	if dir {
		rows, e := l.List(ctx, p)
		if e != nil {
			return e
		}
		if len(rows) > 0 {
			return errors.New("分组非空，停止删除")
		}
	}
	_, e := l.call(ctx, "DELETE", endpoint, nil)
	return e
}
func (l *Library) Close() error { l.client.CloseIdleConnections(); return nil }
func (l *Library) Import(ctx context.Context, payload, parent, name string, t *Task, item *Item, checkpoint func(string) error) (string, error) {
	parent = l.actual(parent)
	cid, pid := libParts(parent)
	if cid == "" {
		return "", errors.New("请在目标栏打开媒体库合集")
	}
	settings := l.c.Settings
	if settings["binding_id"] == "" {
		return "", errors.New("请先验证媒体库与移动云盘目录绑定")
	}
	if item.Meta == nil {
		item.Meta = map[string]any{}
	}
	cloudConn, e := l.store.Connection(settings["cloud_connection_id"], true)
	if e != nil {
		return "", e
	}
	cloud, e := OpenCloud(ctx, l.store, cloudConn)
	if e != nil {
		return "", e
	}
	defer cloud.Close()
	if cloud.account != settings["cloud_account"] {
		return "", errors.New("云盘账号与绑定不一致")
	}
	if str(item.Meta["registration_id"]) == "" {
		plan, e := l.call(ctx, "POST", "direct-transfers/prepare", map[string]any{"client_id": t.ID + ":" + fingerprint(item.Path), "binding_id": settings["binding_id"], "source_id": settings["source_id"], "directory": "", "collection_id": cid, "collection_parent_id": nullable(pid), "filename": name, "plaintext_sha256": item.SHA, "plaintext_size": item.Size})
		if e != nil {
			return "", e
		}
		if plan["status"] == "waiting_duplicate" {
			return "", errors.New("相同内容正在上传，请稍后重试")
		}
		if plan["status"] == "deduplicated" {
			item.Meta["registration_id"] = plan["registration_id"]
			item.Meta["video_id"] = plan["video_id"]
			item.Meta["registered"] = true
		} else {
			item.Meta["registration_id"] = plan["id"]
		}
		for _, key := range []string{"physical_key", "target_key", "key_version"} {
			item.Meta[key] = plan[key]
		}
		if e = checkpoint("registering"); e != nil {
			return "", e
		}
	}
	registration := str(item.Meta["registration_id"])
	if registration == "" {
		return "", errors.New("缺少可恢复的系统登记凭据，来源保留")
	}
	uploadContext, cancelUpload := context.WithCancel(ctx)
	defer cancelUpload()
	ctx = uploadContext
	heartbeatDone := make(chan struct{})
	defer close(heartbeatDone)
	go func() {
		timer := time.NewTicker(5 * time.Minute)
		defer timer.Stop()
		for {
			select {
			case <-heartbeatDone:
				return
			case <-ctx.Done():
				return
			case <-timer.C:
				if _, err := l.call(ctx, "POST", "direct-transfers/"+registration+"/heartbeat", map[string]any{}); err != nil {
					cancelUpload()
					return
				}
			}
		}
	}()

	if item.Meta["registered"] != true {
		if _, e = l.call(ctx, "POST", "direct-transfers/"+registration+"/heartbeat", map[string]any{}); e != nil {
			return "", e
		}
		config, e := l.call(ctx, "GET", "direct-transfers/libraries/"+settings["source_id"]+"/crypto", nil)
		if e != nil {
			return "", e
		}
		if str(config["key_version"]) != str(item.Meta["key_version"]) {
			return "", errors.New("媒体库密钥版本已改变，请重新绑定")
		}
		physical := str(item.Meta["target_key"])
		crypt := object(config["crypt"])
		if config["encoding"] != "identity" {
			key, e := base64.StdEncoding.DecodeString(str(crypt["name_key_b64"]))
			if e != nil {
				return "", e
			}
			tweak, e := base64.StdEncoding.DecodeString(str(crypt["name_tweak_b64"]))
			if e != nil {
				return "", e
			}
			physical, e = EncodePath(physical, key, tweak)
			clear(key)
			clear(tweak)
			if e != nil {
				return "", e
			}
		}
		if physical != str(item.Meta["physical_key"]) {
			return "", errors.New("Go 与媒体库路径加密结果不一致")
		}
		ciphertext := payload
		sha := item.SHA
		if config["encoding"] != "identity" {
			ciphertext = payload + ".crypt"
			sha = str(item.Meta["cipher_sha"])
			if _, x := os.Stat(ciphertext); sha == "" || x != nil {
				nonce := randomNonce()
				if v := str(item.Meta["nonce"]); v != "" {
					nonce, e = base64.StdEncoding.DecodeString(v)
					if e != nil {
						return "", e
					}
				}
				item.Meta["nonce"] = base64.StdEncoding.EncodeToString(nonce)
				if e = checkpoint("encrypting"); e != nil {
					return "", e
				}
				key, e := base64.StdEncoding.DecodeString(str(crypt["data_key_b64"]))
				if e != nil {
					return "", e
				}
				sha, e = EncryptFile(ctx, payload, ciphertext, item.SHA, key, nonce, nil)
				if e != nil {
					return "", e
				}
				item.Meta["cipher_sha"] = sha
				if e = checkpoint("uploading"); e != nil {
					return "", e
				}
			}
		}
		session := object(item.Meta["cloud_session"])
		item.Meta["cloud_session"] = session
		if item.Meta["promoted"] != true {
			stage, e := cloud.directory(ctx, settings["cloud_root_id"], ".imagefind-upload-"+t.ID+"-"+fingerprint(item.Path)[:12], true)
			if e != nil {
				return "", e
			}
			if e = cloud.upload(ctx, ciphertext, stage, path.Base(physical), sha, session, func() error { return checkpoint("uploading") }, func(n int64) {
				var base int64
				for _, v := range t.Plan {
					if v.Committed && v.Kind != "folder" {
						base += v.Size
					}
				}
				t.Done = min(t.Size, base+n*item.Size/max(1, infoSize(ciphertext)))
			}); e != nil {
				return "", e
			}
			target, e := cloud.directory(ctx, settings["cloud_root_id"], path.Dir(physical), true)
			if e != nil {
				return "", e
			}
			existing, x := cloud.child(ctx, target, path.Base(physical))
			if x != nil && !errors.Is(x, ErrMissing) {
				return "", x
			}
			if x == nil && str(existing["fileId"]) != str(session["fileId"]) {
				return "", errors.New("云盘目标被占用，暂存对象保留")
			}
			if errors.Is(x, ErrMissing) {
				if _, e = cloud.post(ctx, "/file/batchMove", map[string]any{"fileIds": []any{session["fileId"]}, "toParentFileId": target}); e != nil {
					return "", e
				}
			}
			confirmed := false
			for attempt := 0; attempt < 6; attempt++ {
				v, err := cloud.child(ctx, target, path.Base(physical))
				if err == nil && str(v["fileId"]) == str(session["fileId"]) && number(v["size"]) == infoSize(ciphertext) {
					confirmed = true
					break
				}
				select {
				case <-ctx.Done():
					return "", ctx.Err()
				case <-time.After(time.Duration(1<<attempt) * time.Second):
				}
			}
			if !confirmed {
				return "", errors.New("等待网盘移动完成，请重试登记")
			}
			item.Meta["promoted"] = true
			if e = checkpoint("registering"); e != nil {
				return "", e
			}
		}
		receipt, e := l.call(ctx, "POST", "direct-transfers/"+registration+"/complete", map[string]any{"cloud_file_id": session["fileId"], "ciphertext_sha256": sha})
		if e != nil {
			return "", e
		}
		item.Meta["video_id"] = receipt["video_id"]
		item.Meta["registered"] = true
		if e = checkpoint("registering"); e != nil {
			return "", e
		}
	}
	for attempt := 0; attempt < 30; attempt++ {
		receipt, e := l.call(ctx, "GET", "direct-transfers/"+registration, nil)
		if e != nil {
			return "", e
		}
		if receipt["organization_error"] != nil && str(receipt["organization_error"]) != "" {
			return "", errors.New("媒体库归属失败：" + str(receipt["organization_error"]))
		}
		item.Meta["media_status"] = receipt["media_status"]
		if receipt["organization_status"] == "completed" && str(receipt["video_id"]) != "" {
			item.Meta["video_id"] = receipt["video_id"]
			item.Meta["organization_status"] = "completed"
			if e = checkpoint("registering"); e != nil {
				return "", e
			}
			return join(cid, "@"+str(receipt["video_id"])+"~"+str(receipt["video_id"])), nil
		}
		select {
		case <-ctx.Done():
			return "", ctx.Err()
		case <-time.After(2 * time.Second):
		}
	}
	return "", errors.New("等待媒体库登记和归属完成，请稍后重试；上传分片保留")
}
func (l *Library) Verify(ctx context.Context, item *Item) error {
	if item.Meta["organization_status"] != "completed" {
		return errors.New("系统归属尚未完成，来源保留")
	}
	v, e := l.call(ctx, "POST", "direct-transfers/"+str(item.Meta["registration_id"])+"/verify-content", map[string]any{})
	if e != nil {
		return e
	}
	if v["verified"] != true || str(v["sha256"]) != item.SHA {
		return errors.New("服务端完整校验未通过，来源保留")
	}
	return nil
}
func (e *Engine) libraryReferences(ctx context.Context, t *Task, target *Library) error {
	sourceCID, _ := libParts(t.Source.Path)
	targetCID, targetPID := libParts(t.Target.Path)
	if targetCID == "" || targetCID == "_" {
		return errors.New("请先打开目标合集")
	}
	if sourceCID == "_" {
		sourceCID = ""
	}
	ids := []string{}
	for _, item := range t.Entries {
		ids = append(ids, libNode(item.Path))
	}
	action := "copy"
	if t.Action == "cut" {
		action = "move"
	}
	_, err := target.call(ctx, "POST", "collections/operations", map[string]any{"action": action, "source_collection_id": nullable(sourceCID), "item_ids": ids, "target_collection_id": targetCID, "target_parent_id": nullable(targetPID), "request_id": t.ID})
	if err != nil {
		return err
	}
	for i := range t.Plan {
		t.Plan[i].Committed = true
		t.Plan[i].Deleted = t.Action == "cut"
	}
	t.Done = t.Size
	return e.save(ctx, t, "completed")
}
func nullable(s string) any {
	if s == "" {
		return nil
	}
	return s
}
func (s *Server) libraries(w http.ResponseWriter, r *http.Request) {
	c, e := s.Store.Connection(r.PathValue("id"), true)
	if e != nil {
		fail(w, 404, e)
		return
	}
	l, e := OpenLibrary(r.Context(), s.Store, c)
	if e != nil {
		fail(w, 400, e)
		return
	}
	defer l.Close()
	v, e := l.request(r.Context(), "GET", "direct-transfers/libraries", nil, true)
	if e != nil {
		fail(w, 400, e)
		return
	}
	respond(w, 200, v)
}
func (s *Server) bindLibrary(w http.ResponseWriter, r *http.Request) {
	s.connectionMu.Lock()
	defer s.connectionMu.Unlock()
	c, e := s.Store.Connection(r.PathValue("id"), true)
	if e != nil {
		fail(w, 404, e)
		return
	}
	if c.Type != "library" {
		fail(w, 400, errors.New("需要媒体库连接"))
		return
	}
	var body struct {
		Cloud    string `json:"cloud_connection_id"`
		Source   string `json:"source_id"`
		Root     string `json:"cloud_root_id"`
		RootPath string `json:"cloud_root_path"`
	}
	if e = decode(w, r, &body); e != nil {
		fail(w, 400, e)
		return
	}
	cc, e := s.Store.Connection(body.Cloud, true)
	if e != nil || cc.Type != "cloud139" {
		fail(w, 400, errors.New("请选择移动云盘授权"))
		return
	}
	cloud, e := OpenCloud(r.Context(), s.Store, cc)
	if e != nil {
		fail(w, 400, e)
		return
	}
	defer cloud.Close()
	if body.Root == "" {
		body.Root, e = cloud.directory(r.Context(), cloud.root, body.RootPath, false)
		if e != nil {
			fail(w, 400, e)
			return
		}
	}
	l, e := OpenLibrary(r.Context(), s.Store, c)
	if e != nil {
		fail(w, 400, e)
		return
	}
	defer l.Close()
	key := "binding:" + c.ID
	pending := map[string]any{}
	if b, x := s.Store.Get(key); x == nil {
		_ = json.Unmarshal(b, &pending)
	}
	if str(pending["source_id"]) != body.Source || str(pending["cloud_root_id"]) != body.Root || str(pending["cloud_account"]) != cloud.account || now()-number(pending["created_at"]) > int64(time.Hour/time.Millisecond) {
		pending, e = l.call(r.Context(), "POST", "direct-transfers/bindings", map[string]any{"source_id": body.Source, "cloud_root_id": body.Root, "cloud_account": cloud.account})
		if e != nil {
			fail(w, 400, e)
			return
		}
		pending["source_id"] = body.Source
		pending["cloud_root_id"] = body.Root
		pending["cloud_account"] = cloud.account
		pending["created_at"] = now()
	}
	save := func() error { return s.Store.Set(key, jsonBytes(pending)) }
	if e = save(); e != nil {
		fail(w, 500, e)
		return
	}
	dir, e := s.Store.Cache(c.ID)
	if e != nil {
		fail(w, 500, e)
		return
	}
	file := filepath.Join(dir, "binding-probe")
	if e = os.WriteFile(file, []byte(str(pending["probe_content"])), 0600); e != nil {
		fail(w, 500, e)
		return
	}
	hash, _, e := hashFile(file)
	if e != nil {
		fail(w, 400, e)
		return
	}
	session := object(pending["upload"])
	pending["upload"] = session
	if e = cloud.upload(r.Context(), file, body.Root, str(pending["probe_name"]), hash, session, save, func(int64) {}); e != nil {
		fail(w, 400, e)
		return
	}
	if _, e = l.call(r.Context(), "POST", "direct-transfers/bindings/"+str(pending["binding_id"])+"/verify", map[string]any{}); e != nil {
		fail(w, 409, errors.New("验证尚未完成，请核对云盘目录并点击继续验证"))
		return
	}
	if c.Settings == nil {
		c.Settings = map[string]string{}
	}
	c.Settings["cloud_connection_id"] = body.Cloud
	c.Settings["source_id"] = body.Source
	c.Settings["cloud_root_id"] = body.Root
	c.Settings["cloud_root_path"] = body.RootPath
	c.Settings["cloud_account"] = cloud.account
	c.Settings["binding_id"] = str(pending["binding_id"])
	if e = s.Store.SaveConnection(c); e != nil {
		fail(w, 500, e)
		return
	}
	_, _ = cloud.post(r.Context(), "/recyclebin/batchTrash", map[string]any{"fileIds": []any{session["fileId"]}})
	_, _ = s.Store.DB.Exec("DELETE FROM metadata WHERE key=?", key)
	os.Remove(file)
	public, _ := s.Store.Connection(c.ID, false)
	respond(w, 200, public)
}

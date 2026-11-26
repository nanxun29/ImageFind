package transfer

import (
	"bytes"
	"context"
	"crypto/md5"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"sort"
	"strconv"
	"strings"
	"time"
)

type Cloud struct {
	store                     *Store
	c                         Connection
	auth, account, host, root string
	control, payload          *http.Client
}

func noRedirect(_ *http.Request, _ []*http.Request) error { return http.ErrUseLastResponse }
func jsonBytes(v any) []byte {
	var b bytes.Buffer
	enc := json.NewEncoder(&b)
	enc.SetEscapeHTML(false)
	_ = enc.Encode(v)
	return bytes.TrimSuffix(b.Bytes(), []byte("\n"))
}
func OpenCloud(ctx context.Context, store *Store, c Connection) (*Cloud, error) {
	auth := strings.TrimSpace(strings.TrimPrefix(c.Secrets["authorization"], "Basic "))
	raw, e := base64.StdEncoding.DecodeString(auth)
	if e != nil {
		return nil, errors.New("移动云盘授权不是有效的 Base64")
	}
	parts := strings.SplitN(string(raw), ":", 3)
	if len(parts) != 3 || parts[1] == "" {
		return nil, errors.New("移动云盘授权格式无效")
	}
	client := &Cloud{store: store, c: c, auth: auth, account: parts[1], root: "/", control: &http.Client{Timeout: 45 * time.Second, CheckRedirect: noRedirect}, payload: &http.Client{Timeout: 10 * time.Minute, CheckRedirect: noRedirect}}
	if c.Secrets["root_id"] != "" {
		client.root = c.Secrets["root_id"]
	}
	store.mu.Lock()
	if c.persisted {
		latest, x := store.Connection(c.ID, true)
		if x != nil || latest.Identity != c.Identity {
			store.mu.Unlock()
			return nil, errors.New("连接已变化")
		}
		client.c = latest
		client.auth = latest.Secrets["authorization"]
		decoded, x := base64.StdEncoding.DecodeString(client.auth)
		if x != nil {
			store.mu.Unlock()
			return nil, x
		}
		parts = strings.SplitN(string(decoded), ":", 3)
		if len(parts) != 3 {
			store.mu.Unlock()
			return nil, errors.New("云盘授权无效")
		}
		client.account = parts[1]
	}
	e = client.refresh(ctx, parts)
	store.mu.Unlock()
	if e != nil {
		return nil, e
	}
	if e = client.initialize(ctx); e != nil {
		return nil, e
	}
	return client, nil
}
func providerHost(value string) bool {
	u, e := url.Parse(value)
	if e != nil || u.Scheme != "https" || u.User != nil {
		return false
	}
	h := u.Hostname()
	return h == "yun.139.com" || strings.HasSuffix(h, ".yun.139.com") || strings.HasSuffix(h, ".10086.cn")
}
func cloudSignature(body, stamp, random string) string {
	const safe = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.!~*'()"
	var encoded strings.Builder
	for _, b := range []byte(body) {
		if strings.ContainsRune(safe, rune(b)) {
			encoded.WriteByte(b)
		} else {
			fmt.Fprintf(&encoded, "%%%02X", b)
		}
	}
	chars := strings.Split(encoded.String(), "")
	sort.Strings(chars)
	sorted := base64.StdEncoding.EncodeToString([]byte(strings.Join(chars, "")))
	hash := func(s string) string { h := md5.Sum([]byte(s)); return hex.EncodeToString(h[:]) }
	return strings.ToUpper(hash(hash(sorted) + hash(stamp+":"+random)))
}
func (c *Cloud) refresh(ctx context.Context, parts []string) error {
	fields := strings.Split(parts[2], "|")
	if len(fields) < 4 {
		return nil
	}
	expiry, e := strconv.ParseInt(fields[3], 10, 64)
	if e != nil || expiry-now() > int64(15*24*time.Hour/time.Millisecond) {
		return nil
	}
	if expiry <= now() {
		return errors.New("云盘授权已过期，请重新导入")
	}
	var token, account bytes.Buffer
	_ = xml.EscapeText(&token, []byte(parts[2]))
	_ = xml.EscapeText(&account, []byte(c.account))
	body := "<root><token>" + token.String() + "</token><account>" + account.String() + "</account><clienttype>656</clienttype></root>"
	r, e := http.NewRequestWithContext(ctx, "POST", "https://aas.caiyun.feixin.10086.cn/tellin/authTokenRefresh.do", strings.NewReader(body))
	if e != nil {
		return e
	}
	r.Header.Set("Content-Type", "application/xml")
	response, e := c.control.Do(r)
	if e != nil {
		return e
	}
	defer response.Body.Close()
	var result struct {
		Code  string `xml:"return"`
		Token string `xml:"token"`
	}
	if e = xml.NewDecoder(response.Body).Decode(&result); e != nil {
		return e
	}
	if result.Code != "0" || result.Token == "" {
		return errors.New("云盘授权刷新失败，请重新导入")
	}
	c.auth = base64.StdEncoding.EncodeToString([]byte(parts[0] + ":" + c.account + ":" + result.Token))
	c.c.Secrets["authorization"] = c.auth
	if c.c.persisted {
		return c.store.UpdateSecrets(c.c)
	}
	return nil
}
func (c *Cloud) postURL(ctx context.Context, address string, data any) (map[string]any, error) {
	if !providerHost(address) {
		return nil, errors.New("网盘返回了不可信服务地址")
	}
	body := jsonBytes(data)
	stamp := time.Now().In(time.FixedZone("CST", 8*3600)).Format("2006-01-02 15:04:05")
	random := ID()[:16]
	r, e := http.NewRequestWithContext(ctx, "POST", address, bytes.NewReader(body))
	if e != nil {
		return nil, e
	}
	headers := map[string]string{"Content-Type": "application/json", "Authorization": "Basic " + c.auth, "Caller": "web", "Cms-Device": "default", "Mcloud-Channel": "1000101", "Mcloud-Client": "10701", "Mcloud-Route": "001", "Mcloud-Sign": stamp + "," + random + "," + cloudSignature(string(body), stamp, random), "Mcloud-Version": "7.14.0", "Origin": "https://yun.139.com", "Referer": "https://yun.139.com/w/", "x-DeviceInfo": "||9|7.14.0|chrome|120.0.0.0|||windows 10||zh-CN|||", "x-huawei-channelSrc": "10000034", "x-inner-ntwk": "2", "x-m4c-caller": "PC", "x-m4c-src": "10002", "x-SvcType": "1", "X-Yun-Api-Version": "v1", "X-Yun-App-Channel": "10000034", "X-Yun-Channel-Source": "10000034", "X-Yun-Client-Info": "||13|7.14.0|chrome|120.0.0.0|||windows 10||zh-CN|||dW5kZWZpbmVk||", "X-Yun-Module-Type": "100", "X-Yun-Svc-Type": "1", "Inner-Hcy-Router-Https": "1"}
	for k, v := range headers {
		r.Header.Set(k, v)
	}
	resp, e := c.control.Do(r)
	if e != nil {
		return nil, e
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return nil, fmt.Errorf("云盘请求失败：HTTP %d", resp.StatusCode)
	}
	var result struct {
		Success bool           `json:"success"`
		Message string         `json:"message"`
		Data    map[string]any `json:"data"`
	}
	if e = json.NewDecoder(io.LimitReader(resp.Body, 16<<20)).Decode(&result); e != nil {
		return nil, e
	}
	if !result.Success {
		return nil, errors.New("移动云盘：" + result.Message)
	}
	if result.Data == nil {
		result.Data = map[string]any{}
	}
	return result.Data, nil
}
func (c *Cloud) initialize(ctx context.Context) error {
	m, e := c.postURL(ctx, "https://user-njs.yun.139.com/user/route/qryRoutePolicy", map[string]any{"userInfo": map[string]any{"userType": 1, "accountType": 1, "accountName": c.account}, "modAddrType": 1})
	if e != nil {
		return e
	}
	for _, raw := range slice(m["routePolicyList"]) {
		v := object(raw)
		if str(v["modName"]) == "personal" {
			c.host = strings.TrimRight(str(v["httpsUrl"]), "/")
		}
	}
	if !providerHost(c.host) {
		return errors.New("没有取得有效个人盘地址")
	}
	return nil
}
func (c *Cloud) post(ctx context.Context, p string, v any) (map[string]any, error) {
	return c.postURL(ctx, c.host+p, v)
}
func (c *Cloud) listID(ctx context.Context, id string) ([]map[string]any, error) {
	rows := []map[string]any{}
	cursor := ""
	seen := map[string]bool{}
	for {
		m, e := c.post(ctx, "/file/list", map[string]any{"parentFileId": id, "orderBy": "updated_at", "orderDirection": "DESC", "pageInfo": map[string]any{"pageCursor": cursor, "pageSize": 100}})
		if e != nil {
			return nil, e
		}
		for _, v := range slice(m["items"]) {
			rows = append(rows, object(v))
		}
		cursor = str(m["nextPageCursor"])
		if cursor == "" {
			return rows, nil
		}
		if seen[cursor] {
			return nil, errors.New("网盘分页游标重复")
		}
		seen[cursor] = true
	}
}
func (c *Cloud) child(ctx context.Context, parent, name string) (map[string]any, error) {
	rows, e := c.listID(ctx, parent)
	if e != nil {
		return nil, e
	}
	for _, v := range rows {
		if str(v["name"]) == name {
			return v, nil
		}
	}
	return nil, ErrMissing
}
func (c *Cloud) directory(ctx context.Context, root, p string, create bool) (string, error) {
	p, e := clean(p)
	if e != nil {
		return "", e
	}
	if p == "" {
		return root, nil
	}
	for _, n := range strings.Split(p, "/") {
		v, e := c.child(ctx, root, n)
		if errors.Is(e, ErrMissing) && create {
			v, e = c.post(ctx, "/file/create", map[string]any{"parentFileId": root, "name": n, "type": "folder", "description": "", "fileRenameMode": "force_rename"})
		}
		if e != nil {
			return "", e
		}
		if str(v["name"]) != "" && str(v["name"]) != n {
			return "", errors.New("云盘目录名称冲突")
		}
		root = str(v["fileId"])
		if root == "" {
			return "", errors.New("目录 ID 缺失")
		}
	}
	return root, nil
}
func (c *Cloud) upload(ctx context.Context, file, parent, name, sha string, session map[string]any, checkpoint func() error, progress func(int64)) error {
	info, e := os.Stat(file)
	if e != nil {
		return e
	}
	size := info.Size()
	partSize := int64(100 << 20)
	if size > 30<<30 {
		partSize = 512 << 20
	}
	count := (size + partSize - 1) / partSize
	part := func(i int64) map[string]any {
		return map[string]any{"partNumber": i + 1, "partSize": min(partSize, size-i*partSize), "parallelHashCtx": map[string]any{"partOffset": i * partSize}}
	}
	if str(session["fileId"]) == "" {
		infos := []any{}
		for i := int64(0); i < min(100, count); i++ {
			infos = append(infos, part(i))
		}
		m, e := c.post(ctx, "/file/create", map[string]any{"contentHash": sha, "contentHashAlgorithm": "SHA256", "contentType": "application/octet-stream", "parallelUpload": false, "partInfos": infos, "size": size, "parentFileId": parent, "name": name, "type": "file", "fileRenameMode": "auto_rename"})
		if e != nil {
			return e
		}
		if str(m["fileName"]) != "" && str(m["fileName"]) != name {
			return errors.New("上传名称冲突，暂存对象保留")
		}
		session["fileId"] = m["fileId"]
		session["uploadId"] = m["uploadId"]
		session["parts"] = []any{}
		session["complete"] = m["exist"] == true || (m["rapidUpload"] == true && m["partInfos"] == nil)
		if str(session["fileId"]) == "" {
			return errors.New("云盘没有返回文件 ID")
		}
		if e = checkpoint(); e != nil {
			return e
		}
	}
	if session["complete"] == true {
		progress(size)
		return nil
	}
	done := map[int64]bool{}
	for _, v := range slice(session["parts"]) {
		done[number(v)] = true
	}
	for start := int64(0); start < count; start += 100 {
		infos := []any{}
		for i := start; i < min(count, start+100); i++ {
			if !done[i+1] {
				infos = append(infos, part(i))
			}
		}
		if len(infos) == 0 {
			continue
		}
		m, e := c.post(ctx, "/file/getUploadUrl", map[string]any{"fileId": session["fileId"], "uploadId": session["uploadId"], "partInfos": infos, "commonAccountInfo": map[string]any{"account": c.account, "accountType": 1}})
		if e != nil {
			return e
		}
		for _, raw := range slice(m["partInfos"]) {
			v := object(raw)
			num := number(v["partNumber"])
			if num < 1 || num > count {
				return errors.New("分片编号无效")
			}
			length := min(partSize, size-(num-1)*partSize)
			address := str(v["uploadUrl"])
			u, e := url.Parse(address)
			if e != nil || u.Scheme != "https" || u.User != nil {
				return errors.New("网盘分片地址无效")
			}
			for attempt := 0; attempt < 4; attempt++ {
				if e = ctx.Err(); e != nil {
					return e
				}
				f, e := os.Open(file)
				if e != nil {
					return e
				}
				body := io.NewSectionReader(f, (num-1)*partSize, length)
				req, e := http.NewRequestWithContext(ctx, "PUT", address, body)
				if e != nil {
					f.Close()
					return e
				}
				req.ContentLength = length
				req.Header.Set("Content-Type", "application/octet-stream")
				req.Header.Set("Origin", "https://yun.139.com")
				req.Header.Set("Referer", "https://yun.139.com/")
				resp, err := c.payload.Do(req)
				f.Close()
				if resp != nil {
					resp.Body.Close()
					if resp.StatusCode >= 200 && resp.StatusCode < 300 {
						err = nil
					} else {
						err = fmt.Errorf("分片上传失败：HTTP %d", resp.StatusCode)
					}
				}
				if err == nil {
					e = nil
					break
				}
				e = err
				if attempt < 3 {
					select {
					case <-ctx.Done():
						return ctx.Err()
					case <-time.After(time.Duration(1<<attempt) * time.Second):
					}
				}
			}
			if e != nil {
				return e
			}
			done[num] = true
			parts := []any{}
			var bytesDone int64
			for n := range done {
				parts = append(parts, n)
				bytesDone += min(partSize, size-(n-1)*partSize)
			}
			session["parts"] = parts
			progress(bytesDone)
			if e = checkpoint(); e != nil {
				return e
			}
		}
	}
	if int64(len(done)) != count {
		return errors.New("仍有未上传分片")
	}
	_, e = c.post(ctx, "/file/complete", map[string]any{"contentHash": sha, "contentHashAlgorithm": "SHA256", "fileId": session["fileId"], "uploadId": session["uploadId"]})
	if e != nil {
		return e
	}
	session["complete"] = true
	progress(size)
	return checkpoint()
}
func (c *Cloud) List(ctx context.Context, p string) ([]Entry, error) {
	id, e := c.directory(ctx, c.root, p, false)
	if e != nil {
		return nil, e
	}
	rows, e := c.listID(ctx, id)
	if e != nil {
		return nil, e
	}
	out := []Entry{}
	for _, v := range rows {
		k := kind(str(v["name"]))
		if v["type"] == "folder" {
			k = "folder"
		}
		out = append(out, Entry{Name: str(v["name"]), Path: join(p, str(v["name"])), Kind: k, Size: number(v["size"])})
	}
	return out, nil
}
func (c *Cloud) Stat(ctx context.Context, p string) (Entry, error) {
	p, e := clean(p)
	if e != nil {
		return Entry{}, e
	}
	if p == "" {
		return Entry{Kind: "folder"}, nil
	}
	parent := ""
	if i := strings.LastIndex(p, "/"); i >= 0 {
		parent = p[:i]
	}
	rows, e := c.List(ctx, parent)
	if e != nil {
		return Entry{}, e
	}
	for _, v := range rows {
		if v.Path == p {
			return v, nil
		}
	}
	return Entry{}, ErrMissing
}
func (c *Cloud) Read(ctx context.Context, p string) (io.ReadCloser, error) {
	p, e := clean(p)
	if e != nil {
		return nil, e
	}
	i := strings.LastIndex(p, "/")
	parent, name := "", p
	if i >= 0 {
		parent, name = p[:i], p[i+1:]
	}
	id, e := c.directory(ctx, c.root, parent, false)
	if e != nil {
		return nil, e
	}
	v, e := c.child(ctx, id, name)
	if e != nil {
		return nil, e
	}
	m, e := c.post(ctx, "/file/getDownloadUrl", map[string]any{"fileId": v["fileId"]})
	if e != nil {
		return nil, e
	}
	address := str(m["url"])
	if m["cdnSwitch"] == true && str(m["cdnUrl"]) != "" {
		address = str(m["cdnUrl"])
	}
	u, e := url.Parse(address)
	if e != nil || u.Scheme != "https" {
		return nil, errors.New("没有安全下载地址")
	}
	req, e := http.NewRequestWithContext(ctx, "GET", address, nil)
	if e != nil {
		return nil, e
	}
	resp, e := c.payload.Do(req)
	if e != nil {
		return nil, e
	}
	if resp.StatusCode != 200 {
		resp.Body.Close()
		return nil, errors.New("云盘下载失败")
	}
	return resp.Body, nil
}
func (c *Cloud) Write(context.Context, string, io.Reader, int64) error {
	return errors.New("请选择已绑定媒体库进行直传")
}
func (c *Cloud) Mkdir(ctx context.Context, p string) error {
	_, e := c.directory(ctx, c.root, p, true)
	return e
}
func (c *Cloud) Commit(context.Context, string, string) error { return ErrReadOnly }
func (c *Cloud) Rename(context.Context, string, string) error { return ErrReadOnly }
func (c *Cloud) Delete(ctx context.Context, p string, dir bool) error {
	p, e := clean(p)
	if e != nil {
		return e
	}
	i := strings.LastIndex(p, "/")
	parent, name := "", p
	if i >= 0 {
		parent, name = p[:i], p[i+1:]
	}
	id, e := c.directory(ctx, c.root, parent, false)
	if e != nil {
		return e
	}
	item, e := c.child(ctx, id, name)
	if e != nil {
		return e
	}
	if dir {
		rows, e := c.listID(ctx, str(item["fileId"]))
		if e != nil {
			return e
		}
		if len(rows) > 0 {
			return errors.New("目录非空")
		}
	}
	_, e = c.post(ctx, "/recyclebin/batchTrash", map[string]any{"fileIds": []any{item["fileId"]}})
	return e
}
func (c *Cloud) Close() error {
	c.control.CloseIdleConnections()
	c.payload.CloseIdleConnections()
	return nil
}
func object(v any) map[string]any {
	if m, ok := v.(map[string]any); ok && m != nil {
		return m
	}
	return map[string]any{}
}
func slice(v any) []any {
	if a, ok := v.([]any); ok {
		return a
	}
	return nil
}
func str(v any) string {
	if v == nil {
		return ""
	}
	if s, ok := v.(string); ok {
		return s
	}
	return fmt.Sprint(v)
}
func number(v any) int64 {
	switch n := v.(type) {
	case int:
		return int64(n)
	case int64:
		return n
	case float64:
		return int64(n)
	case json.Number:
		i, _ := n.Int64()
		return i
	case string:
		i, _ := strconv.ParseInt(n, 10, 64)
		return i
	}
	return 0
}

package transfer

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func serverFixture(t *testing.T) (*Server, *http.Cookie, string, string) {
	t.Helper()
	dir := t.TempDir()
	root := filepath.Join(dir, "root")
	os.Mkdir(root, 0700)
	pass := filepath.Join(dir, "password")
	os.WriteFile(pass, []byte("test-password-123456"), 0600)
	app, e := NewServer(Config{DataDir: filepath.Join(dir, "data"), Roots: map[string]string{"files": root}, AdminPasswordFile: pass, WebDir: dir, SevenZip: "7zz"})
	if e != nil {
		t.Fatal(e)
	}
	t.Cleanup(app.Close)
	res := httptest.NewRecorder()
	req := httptest.NewRequest("POST", "/api/v1/auth/login", strings.NewReader(`{"password":"test-password-123456"}`))
	app.Handler().ServeHTTP(res, req)
	if res.Code != 200 {
		t.Fatal(res.Code, res.Body.String())
	}
	var result map[string]string
	json.Unmarshal(res.Body.Bytes(), &result)
	return app, res.Result().Cookies()[0], result["csrf"], root
}
func request(t *testing.T, app *Server, cookie *http.Cookie, csrf, method, address string, body any) *httptest.ResponseRecorder {
	t.Helper()
	var data io.Reader
	if body != nil {
		data = bytes.NewReader(jsonBytes(body))
	}
	req := httptest.NewRequest(method, address, data)
	if cookie != nil {
		req.AddCookie(cookie)
	}
	if csrf != "" {
		req.Header.Set("X-CSRF-Token", csrf)
	}
	res := httptest.NewRecorder()
	app.Handler().ServeHTTP(res, req)
	return res
}
func TestAuthenticationAndCSRFAreRequired(t *testing.T) {
	app, cookie, csrf, _ := serverFixture(t)
	if got := request(t, app, nil, "", "GET", "/api/v1/locations", nil); got.Code != 401 {
		t.Fatal(got.Code)
	}
	if got := request(t, app, cookie, "", "POST", "/api/v1/tasks", map[string]any{}); got.Code != 403 {
		t.Fatal(got.Code)
	}
	if got := request(t, app, cookie, csrf, "GET", "/api/v1/locations", nil); got.Code != 200 {
		t.Fatal(got.Code)
	}
	r := httptest.NewRequest("POST", "/api/v1/tasks", strings.NewReader(`{}`))
	r.AddCookie(cookie)
	r.Header.Set("X-CSRF-Token", csrf)
	r.Header.Set("Origin", "http://other.example")
	res := httptest.NewRecorder()
	app.Handler().ServeHTTP(res, r)
	if res.Code != 403 {
		t.Fatal("accepted cross-origin mutation")
	}
}

func TestUntrustedFilesCannotExecuteInConsoleOrigin(t *testing.T) {
	app, cookie, _, root := serverFixture(t)
	file(t, filepath.Join(root, "page.html"), "<script>fetch('/api/v1/locations')</script>")
	location := Location{Kind: "local", Root: "files", Path: "page.html"}
	res := request(t, app, cookie, "", "GET", "/api/v1/files?location="+url.QueryEscape(string(jsonBytes(location))), nil)
	if res.Code != 200 || !strings.HasPrefix(res.Header().Get("Content-Disposition"), "attachment") || res.Header().Get("Content-Type") != "application/octet-stream" || !strings.Contains(res.Header().Get("Content-Security-Policy"), "sandbox") {
		t.Fatal(res.Code, res.Header())
	}
}

func TestConsoleAllowsWasmHashingWithoutGeneralEval(t *testing.T) {
	app, _, _, _ := serverFixture(t)
	res := request(t, app, nil, "", "GET", "/", nil)
	policy := res.Header().Get("Content-Security-Policy")
	if !strings.Contains(policy, "'wasm-unsafe-eval'") || strings.Contains(policy, "'unsafe-eval'") {
		t.Fatal("browser file hashing CSP", policy)
	}
}
func TestBrowserUploadChecksChunksAndFinalHash(t *testing.T) {
	app, cookie, csrf, root := serverFixture(t)
	payload := []byte("browser payload 中文")
	hash := sha256.Sum256(payload)
	sha := hex.EncodeToString(hash[:])
	target := Location{Kind: "local", Root: "files"}
	res := request(t, app, cookie, csrf, "POST", "/api/v1/uploads", Upload{Target: target, Files: []UploadFile{{Path: "目录/file.txt", Size: int64(len(payload)), SHA: sha}}})
	if res.Code != 201 {
		t.Fatal(res.Code, res.Body.String())
	}
	var response struct {
		Upload Upload `json:"upload"`
	}
	json.Unmarshal(res.Body.Bytes(), &response)
	id := response.Upload.ID
	put := func(hash string) *httptest.ResponseRecorder {
		req := httptest.NewRequest("PUT", "/api/v1/uploads/"+id+"/files/0/chunks/0", bytes.NewReader(payload))
		req.AddCookie(cookie)
		req.Header.Set("X-CSRF-Token", csrf)
		req.Header.Set("X-Chunk-SHA256", hash)
		res := httptest.NewRecorder()
		app.Handler().ServeHTTP(res, req)
		return res
	}
	if res = put(strings.Repeat("0", 64)); res.Code != 400 {
		t.Fatal("accepted bad chunk", res.Code)
	}
	if res = put(sha); res.Code != 200 {
		t.Fatal(res.Code, res.Body.String())
	}
	if res = put(sha); res.Code != 200 {
		t.Fatal("chunk retry", res.Code, res.Body.String())
	}
	res = request(t, app, cookie, csrf, "POST", "/api/v1/uploads/"+id+"/complete", map[string]any{})
	if res.Code != 202 {
		t.Fatal(res.Code, res.Body.String())
	}
	var complete struct {
		ID string `json:"task_id"`
	}
	json.Unmarshal(res.Body.Bytes(), &complete)
	job, e := app.Store.Task(complete.ID)
	if e != nil {
		t.Fatal(e)
	}
	if e = app.Engine.execute(context.Background(), &job); e != nil {
		t.Fatal(e)
	}
	b, e := os.ReadFile(filepath.Join(root, "目录", "file.txt"))
	if e != nil || !bytes.Equal(b, payload) {
		t.Fatal("upload transfer failed", e)
	}
	again := request(t, app, cookie, csrf, "POST", "/api/v1/uploads/"+id+"/complete", map[string]any{})
	if again.Code != 200 {
		t.Fatal("finish not idempotent")
	}
}
func TestPublicTaskDoesNotLeakCloudSession(t *testing.T) {
	value := Task{Meta: map[string]any{"authorization": "secret"}, Plan: []Item{{Meta: map[string]any{"upload_url": "secret URL"}}}}
	b, _ := json.Marshal(publicTasks([]Task{value}))
	if bytes.Contains(b, []byte("secret")) {
		t.Fatal("task secret leak")
	}
}
func TestMissingMasterKeyIsNotSilentlyReplaced(t *testing.T) {
	dir := t.TempDir()
	store, e := OpenStore(dir)
	if e != nil {
		t.Fatal(e)
	}
	store.Close()
	os.WriteFile(filepath.Join(dir, "credentials.key"), []byte("broken"), 0600)
	if s, e := OpenStore(dir); e == nil {
		s.Close()
		t.Fatal("accepted corrupt master key")
	}
}

func TestDeletedMasterKeyAndFutureSchemaAreRejected(t *testing.T) {
	dir := t.TempDir()
	s, e := OpenStore(dir)
	if e != nil {
		t.Fatal(e)
	}
	s.Close()
	keyPath := filepath.Join(dir, "credentials.key")
	key, _ := os.ReadFile(keyPath)
	os.Remove(keyPath)
	if next, e := OpenStore(dir); e == nil {
		next.Close()
		t.Fatal("missing key replaced")
	}
	if _, e := os.Stat(keyPath); !os.IsNotExist(e) {
		t.Fatal("replacement key created")
	}
	os.WriteFile(keyPath, key, 0600)
	s, e = OpenStore(dir)
	if e != nil {
		t.Fatal(e)
	}
	s.DB.Exec("PRAGMA user_version=99")
	s.Close()
	if next, e := OpenStore(dir); e == nil {
		next.Close()
		t.Fatal("future schema accepted")
	}
}

func TestCredentialsUpdateKeepsOldSecretOnFailureAndPreservesBlankFields(t *testing.T) {
	app, cookie, csrf, _ := serverFixture(t)
	c := Connection{ID: ID(), Type: "webdav", Name: "Files", URL: "https://dav.test/root", Username: "user", Settings: map[string]string{"scope": "same"}, Secrets: map[string]string{"password": "old", "private_key": "obsolete", "passphrase": "obsolete"}}
	if err := app.Store.SaveConnection(c); err != nil {
		t.Fatal(err)
	}
	previous := http.DefaultTransport
	http.DefaultTransport = contractTransport(func(r *http.Request) (*http.Response, error) {
		user, password, _ := r.BasicAuth()
		if user != "user" || password != "new" {
			return &http.Response{StatusCode: 401, Header: make(http.Header), Body: io.NopCloser(strings.NewReader("denied"))}, nil
		}
		return &http.Response{StatusCode: 207, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(`<d:multistatus xmlns:d="DAV:"/>`))}, nil
	})
	t.Cleanup(func() { http.DefaultTransport = previous })
	incoming := c
	incoming.Secrets = map[string]string{"password": "wrong"}
	if response := request(t, app, cookie, csrf, "POST", "/api/v1/connections", incoming); response.Code != 400 {
		t.Fatal(response.Code, response.Body.String())
	}
	stored, _ := app.Store.Connection(c.ID, true)
	if stored.Secrets["password"] != "old" {
		t.Fatal("failed update replaced credential")
	}
	incoming.Secrets = map[string]string{"password": "new", "private_key": "", "passphrase": ""}
	response := request(t, app, cookie, csrf, "POST", "/api/v1/connections", incoming)
	if response.Code != 200 {
		t.Fatal(response.Code, response.Body.String())
	}
	if strings.Contains(response.Body.String(), `"secrets"`) {
		t.Fatal("credentials returned to browser")
	}
	stored, _ = app.Store.Connection(c.ID, true)
	if stored.Secrets["password"] != "new" || stored.Secrets["private_key"] != "" || stored.Secrets["passphrase"] != "" {
		t.Fatal("credential rotation failed")
	}
	incoming.Name = "Renamed"
	incoming.Secrets = nil
	if response = request(t, app, cookie, csrf, "POST", "/api/v1/connections", incoming); response.Code != 200 {
		t.Fatal(response.Code, response.Body.String())
	}
	stored, _ = app.Store.Connection(c.ID, true)
	if stored.Secrets["password"] != "new" || stored.Settings["scope"] != "same" {
		t.Fatal("metadata edit lost credential or settings")
	}
}

func TestChangeConsolePasswordRevokesSessions(t *testing.T) {
	app, cookie, csrf, _ := serverFixture(t)
	response := request(t, app, cookie, csrf, "POST", "/api/v1/auth/password", map[string]string{"old": "test-password-123456", "new": "replacement-password-123456"})
	if response.Code != 200 {
		t.Fatal(response.Code, response.Body.String())
	}
	if response = request(t, app, cookie, "", "GET", "/api/v1/auth/session", nil); response.Code != 401 {
		t.Fatal("old session survived rotation")
	}
	if response = request(t, app, nil, "", "POST", "/api/v1/auth/login", map[string]string{"password": "test-password-123456"}); response.Code != 401 {
		t.Fatal("old password accepted")
	}
	if response = request(t, app, nil, "", "POST", "/api/v1/auth/login", map[string]string{"password": "replacement-password-123456"}); response.Code != 200 {
		t.Fatal("new password rejected")
	}
}

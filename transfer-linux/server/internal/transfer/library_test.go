package transfer

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"strings"
	"testing"
)

type contractTransport func(*http.Request) (*http.Response, error)

func (f contractTransport) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }
func jsonResponse(body string) *http.Response {
	return &http.Response{StatusCode: 200, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(body))}
}

func TestLibraryUnassignedReferencesUseServerOperation(t *testing.T) {
	engine, _, _ := fixture(t)
	task, err := taskFor(engine, "copy", Entry{Name: "photo", Path: "_/@media~media", Kind: "image"})
	if err != nil {
		t.Fatal(err)
	}
	task.Source.Path = ""
	task.Target.Path = "collection/deep"
	task.Plan = []Item{{Entry: Entry{Path: "_/@media~media", Kind: "image"}}}
	lib := &Library{session: map[string]any{}, c: Connection{URL: "https://nas.test"}, client: &http.Client{Transport: contractTransport(func(r *http.Request) (*http.Response, error) {
		var body map[string]any
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			t.Fatal(err)
		}
		if r.URL.Path != "/api/v1/collections/operations" || body["source_collection_id"] != nil || body["target_parent_id"] != "deep" || body["request_id"] != task.ID {
			t.Fatal(body, r.URL)
		}
		if ids := slice(body["item_ids"]); len(ids) != 1 || ids[0] != "media" {
			t.Fatal(ids)
		}
		return jsonResponse(`{"ok":true}`), nil
	})}}
	if err = engine.libraryReferences(context.Background(), &task, lib); err != nil {
		t.Fatal(err)
	}
	if task.Status != "completed" || !task.Plan[0].Committed || task.Plan[0].Deleted {
		t.Fatal("incorrect reference result")
	}
}

func TestLibraryCatalogAndTrustedVerification(t *testing.T) {
	engine, _, _ := fixture(t)
	verified := false
	lib := &Library{store: engine.Store, c: Connection{URL: "https://nas.test", Settings: map[string]string{"source_id": "source"}}, session: map[string]any{"session_token": "token"}, virtualDirectories: map[string]string{}}
	lib.client = &http.Client{Transport: contractTransport(func(r *http.Request) (*http.Response, error) {
		if r.Header.Get("Cookie") != "imagefind_session=token" {
			t.Fatal("missing device session")
		}
		switch r.URL.Path {
		case "/api/v1/direct-transfers/catalog/directory":
			if r.URL.Query().Get("parent_id") != "deep" || r.URL.Query().Get("media_type") != "all" {
				t.Fatal(r.URL)
			}
			return jsonResponse(`{"items":[{"kind":"group","id":"sub","name":"子目录"},{"kind":"image","id":"media","item_id":"membership","video_id":"media","name":"图片.heic","size_bytes":42}],"more":false}`), nil
		case "/api/v1/direct-transfers/registration/verify-content":
			verified = true
			return jsonResponse(`{"verified":true,"sha256":"trusted","fingerprint":"object-version"}`), nil
		default:
			t.Fatalf("unexpected request: %s", r.URL)
			return nil, nil
		}
	})}
	rows, err := lib.List(context.Background(), "collection/deep")
	if err != nil || len(rows) != 2 || rows[1].Path != "collection/@membership~media" || rows[1].Kind != "image" {
		t.Fatalf("%+v %v", rows, err)
	}
	item := &Item{SHA: "trusted", Meta: map[string]any{"registration_id": "registration", "organization_status": "pending"}}
	if lib.Verify(context.Background(), item) == nil || verified {
		t.Fatal("unconfirmed organization must not authorize source deletion")
	}
	item.Meta["organization_status"] = "completed"
	if err = lib.Verify(context.Background(), item); err != nil || !verified {
		t.Fatal(err)
	}
	item.SHA = "device-claim"
	if lib.Verify(context.Background(), item) == nil {
		t.Fatal("untrusted device hash accepted")
	}
}

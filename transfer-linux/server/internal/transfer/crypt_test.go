package transfer

import (
	"context"
	"encoding/hex"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

func TestExistingAndroidNameVectors(t *testing.T) {
	b, err := os.ReadFile("testdata/rclone_names_vectors.json")
	if err != nil {
		t.Fatal(err)
	}
	var vectors struct {
		Key   string            `json:"name_key_hex"`
		Tweak string            `json:"name_tweak_hex"`
		Names map[string]string `json:"names"`
	}
	if err = json.Unmarshal(b, &vectors); err != nil {
		t.Fatal(err)
	}
	key, _ := hex.DecodeString(vectors.Key)
	tweak, _ := hex.DecodeString(vectors.Tweak)
	for plain, want := range vectors.Names {
		actual, err := EncodeName(plain, key, tweak)
		if err != nil || actual != want {
			t.Fatalf("name vector %q: %q != %q: %v", plain, actual, want, err)
		}
	}
}
func TestLibsodiumContentVectors(t *testing.T) {
	b, err := os.ReadFile("testdata/content_vectors.json")
	if err != nil {
		t.Fatal(err)
	}
	var vectors struct {
		Cases []struct {
			Length int    `json:"length"`
			SHA    string `json:"sha256"`
		} `json:"cases"`
	}
	if err = json.Unmarshal(b, &vectors); err != nil {
		t.Fatal(err)
	}
	for _, v := range vectors.Cases {
		dir := t.TempDir()
		source, out := filepath.Join(dir, "source"), filepath.Join(dir, "encrypted")
		payload := make([]byte, v.Length)
		for i := range payload {
			payload[i] = byte(i % 251)
		}
		os.WriteFile(source, payload, 0600)
		hash, _, _ := hashFile(source)
		key, nonce := make([]byte, 32), make([]byte, 24)
		for i := range key {
			key[i] = byte(i)
		}
		for i := range nonce {
			nonce[i] = byte(255 - i)
		}
		actual, err := EncryptFile(context.Background(), source, out, hash, key, nonce, nil)
		if err != nil || actual != v.SHA {
			t.Fatalf("libsodium content vector at %d: %s != %s: %v", v.Length, actual, v.SHA, err)
		}
	}
}
func TestEncryptionSourceHashMismatchDoesNotPublish(t *testing.T) {
	dir := t.TempDir()
	source, out := filepath.Join(dir, "source"), filepath.Join(dir, "encrypted")
	os.WriteFile(source, []byte("different"), 0600)
	_, err := EncryptFile(context.Background(), source, out, "wrong hash", make([]byte, 32), make([]byte, 24), nil)
	if err == nil {
		t.Fatal("accepted changed source")
	}
	if _, err = os.Stat(out); !os.IsNotExist(err) {
		t.Fatal("published changed encrypted stream")
	}
}

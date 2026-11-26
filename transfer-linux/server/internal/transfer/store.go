package transfer

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	_ "modernc.org/sqlite"
	"os"
	"path/filepath"
	"sync"
)

type Store struct {
	DB   *sql.DB
	Dir  string
	aead cipher.AEAD
	mu   sync.Mutex
}

func OpenStore(dir string) (*Store, error) {
	if err := os.MkdirAll(dir, 0700); err != nil {
		return nil, err
	}
	keyPath := filepath.Join(dir, "credentials.key")
	key, err := os.ReadFile(keyPath)
	if os.IsNotExist(err) {
		if _, e := os.Stat(filepath.Join(dir, "transfer.sqlite")); e == nil {
			return nil, errors.New("凭据主密钥丢失，请恢复整个数据卷备份")
		}
		key = make([]byte, 32)
		if _, err = rand.Read(key); err != nil {
			return nil, err
		}
		f, e := os.OpenFile(keyPath, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
		if e != nil {
			return nil, e
		}
		_, e = f.Write(key)
		if e == nil {
			e = f.Sync()
		}
		f.Close()
		if e != nil {
			return nil, e
		}
	} else if err != nil {
		return nil, err
	}
	if len(key) != 32 {
		return nil, errors.New("凭据主密钥无效；请恢复数据卷备份")
	}
	block, _ := aes.NewCipher(key)
	aead, _ := cipher.NewGCM(block)
	db, err := sql.Open("sqlite", filepath.Join(dir, "transfer.sqlite"))
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1)
	var schema int
	if err = db.QueryRow("PRAGMA user_version").Scan(&schema); err != nil {
		db.Close()
		return nil, err
	}
	if schema > 1 {
		db.Close()
		return nil, errors.New("数据库版本高于本程序，请使用匹配版本")
	}
	_, err = db.Exec(`PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA busy_timeout=5000;
 CREATE TABLE IF NOT EXISTS metadata(key TEXT PRIMARY KEY,value BLOB NOT NULL);
 CREATE TABLE IF NOT EXISTS connections(id TEXT PRIMARY KEY, public TEXT NOT NULL,secrets BLOB NOT NULL);
 CREATE TABLE IF NOT EXISTS tasks(id TEXT PRIMARY KEY,request_id TEXT UNIQUE,payload TEXT NOT NULL);
 CREATE TABLE IF NOT EXISTS uploads(id TEXT PRIMARY KEY,payload TEXT NOT NULL);
 PRAGMA user_version=1;`)
	if err != nil {
		db.Close()
		return nil, err
	}
	return &Store{DB: db, Dir: dir, aead: aead}, nil
}
func (s *Store) Close() error { return s.DB.Close() }
func (s *Store) seal(value []byte) []byte {
	nonce := make([]byte, s.aead.NonceSize())
	if _, e := rand.Read(nonce); e != nil {
		panic(e)
	}
	return s.aead.Seal(nonce, nonce, value, nil)
}
func (s *Store) unseal(value []byte) ([]byte, error) {
	n := s.aead.NonceSize()
	if len(value) < n {
		return nil, errors.New("凭据已损坏")
	}
	return s.aead.Open(nil, value[:n], value[n:], nil)
}
func (s *Store) Get(key string) ([]byte, error) {
	var v []byte
	err := s.DB.QueryRow("SELECT value FROM metadata WHERE key=?", key).Scan(&v)
	return v, err
}
func (s *Store) Set(key string, value []byte) error {
	_, e := s.DB.Exec("INSERT INTO metadata VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value", key, value)
	return e
}
func (s *Store) SaveConnection(c Connection) error {
	if c.ID == "" {
		c.ID = ID()
	}
	if c.Secrets == nil {
		old, e := s.Connection(c.ID, true)
		if e == nil {
			c.Secrets = old.Secrets
		} else {
			c.Secrets = map[string]string{}
		}
	}
	secret, _ := json.Marshal(c.Secrets)
	c.Secrets = nil
	settings, _ := json.Marshal(c.Settings)
	identity := sha256.Sum256([]byte(fmt.Sprintf("%s\n%s\n%s\n%s\n%s", c.Type, c.URL, c.Username, c.Domain, settings)))
	c.Identity = hex.EncodeToString(identity[:])
	public, _ := json.Marshal(c)
	_, e := s.DB.Exec("INSERT INTO connections VALUES(?,?,?) ON CONFLICT(id) DO UPDATE SET public=excluded.public,secrets=excluded.secrets", c.ID, string(public), s.seal(secret))
	return e
}
func (s *Store) Connection(id string, secrets bool) (Connection, error) {
	var c Connection
	c.persisted = true
	var p string
	var b []byte
	e := s.DB.QueryRow("SELECT public,secrets FROM connections WHERE id=?", id).Scan(&p, &b)
	if e != nil {
		return c, e
	}
	if e = json.Unmarshal([]byte(p), &c); e != nil {
		return c, e
	}
	if secrets {
		b, e = s.unseal(b)
		if e != nil {
			return c, e
		}
		e = json.Unmarshal(b, &c.Secrets)
	}
	return c, e
}
func (s *Store) Connections() ([]Connection, error) {
	rows, e := s.DB.Query("SELECT public FROM connections ORDER BY rowid")
	if e != nil {
		return nil, e
	}
	defer rows.Close()
	out := []Connection{}
	for rows.Next() {
		var p string
		var c Connection
		if e = rows.Scan(&p); e != nil {
			return nil, e
		}
		if e = json.Unmarshal([]byte(p), &c); e != nil {
			return nil, e
		}
		out = append(out, c)
	}
	return out, rows.Err()
}
func (s *Store) SaveTask(t *Task) error {
	t.Updated = now()
	b, e := json.Marshal(t)
	if e != nil {
		return e
	}
	var request any
	if t.RequestID != "" {
		request = t.RequestID
	}
	_, e = s.DB.Exec("INSERT INTO tasks VALUES(?,?,?) ON CONFLICT(id) DO UPDATE SET payload=excluded.payload", t.ID, request, string(b))
	return e
}
func (s *Store) Task(id string) (Task, error) {
	var t Task
	var b string
	e := s.DB.QueryRow("SELECT payload FROM tasks WHERE id=?", id).Scan(&b)
	if e == nil {
		e = json.Unmarshal([]byte(b), &t)
	}
	return t, e
}
func (s *Store) Tasks() ([]Task, error) {
	rows, e := s.DB.Query("SELECT payload FROM tasks ORDER BY rowid DESC")
	if e != nil {
		return nil, e
	}
	defer rows.Close()
	out := []Task{}
	for rows.Next() {
		var b string
		var t Task
		if e = rows.Scan(&b); e != nil {
			return nil, e
		}
		if e = json.Unmarshal([]byte(b), &t); e != nil {
			return nil, e
		}
		out = append(out, t)
	}
	return out, rows.Err()
}
func (s *Store) Cache(id string) (string, error) {
	if !validID(id) {
		return "", errors.New("无效任务 ID")
	}
	p := filepath.Join(s.Dir, "queue", id)
	return p, os.MkdirAll(p, 0700)
}

func (s *Store) ClearCache(id string) error {
	if !validID(id) {
		return errors.New("无效任务 ID")
	}
	root, err := filepath.Abs(filepath.Join(s.Dir, "queue"))
	if err != nil {
		return err
	}
	target := filepath.Join(root, id)
	relative, err := filepath.Rel(root, target)
	if err != nil || relative != id {
		return errors.New("缓存目录越界")
	}
	return os.RemoveAll(target)
}
func (s *Store) UpdateSecrets(c Connection) error {
	if c.Identity == "" {
		return nil
	}
	b, _ := json.Marshal(c.Secrets)
	result, e := s.DB.Exec("UPDATE connections SET secrets=? WHERE id=? AND json_extract(public,'$.identity')=?", s.seal(b), c.ID, c.Identity)
	if e != nil {
		return e
	}
	n, e := result.RowsAffected()
	if e == nil && n != 1 {
		return errors.New("连接已改变，停止凭据刷新")
	}
	return e
}
func validID(id string) bool {
	if len(id) != 32 {
		return false
	}
	_, e := hex.DecodeString(id)
	return e == nil
}
func hashReader(r io.Reader) (string, int64, error) {
	h := sha256.New()
	n, e := io.Copy(h, r)
	return hex.EncodeToString(h.Sum(nil)), n, e
}
func hashFile(path string) (string, int64, error) {
	f, e := os.Open(path)
	if e != nil {
		return "", 0, e
	}
	defer f.Close()
	return hashReader(f)
}

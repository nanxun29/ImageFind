package transfer

import (
	"context"
	"errors"
	"fmt"
	"github.com/pkg/sftp"
	"golang.org/x/crypto/ssh"
	"io"
	"net"
	"net/url"
	"os"
	"path"
	"time"
)

type HostKeyError struct{ Fingerprint string }

func (e *HostKeyError) Error() string {
	return "请核对并确认 SSH 主机指纹：" + e.Fingerprint
}

type SFTP struct {
	ssh  *ssh.Client
	sftp *sftp.Client
}

func OpenSFTP(ctx context.Context, c Connection) (*SFTP, error) {
	return openSFTP(ctx, c, (&net.Dialer{Timeout: 15 * time.Second}).DialContext)
}
func openSFTP(ctx context.Context, c Connection, dial func(context.Context, string, string) (net.Conn, error)) (*SFTP, error) {
	u, e := url.Parse(c.URL)
	if e != nil {
		return nil, e
	}
	port := u.Port()
	if port == "" {
		port = "22"
	}
	auth := []ssh.AuthMethod{}
	if c.Secrets["private_key"] != "" {
		var signer ssh.Signer
		if c.Secrets["passphrase"] != "" {
			signer, e = ssh.ParsePrivateKeyWithPassphrase([]byte(c.Secrets["private_key"]), []byte(c.Secrets["passphrase"]))
		} else {
			signer, e = ssh.ParsePrivateKey([]byte(c.Secrets["private_key"]))
		}
		if e != nil {
			return nil, errors.New("私钥或口令无效")
		}
		auth = append(auth, ssh.PublicKeys(signer))
	}
	if c.Secrets["password"] != "" {
		auth = append(auth, ssh.Password(c.Secrets["password"]))
	}
	cfg := &ssh.ClientConfig{User: c.Username, Auth: auth, Timeout: 15 * time.Second, HostKeyCallback: func(_ string, _ net.Addr, key ssh.PublicKey) error {
		actual := ssh.FingerprintSHA256(key)
		if c.HostKey != actual {
			return &HostKeyError{actual}
		}
		return nil
	}}
	raw, e := dial(ctx, "tcp", net.JoinHostPort(u.Hostname(), port))
	if e != nil {
		return nil, e
	}
	raw.SetDeadline(time.Now().Add(20 * time.Second))
	conn, ch, req, e := ssh.NewClientConn(raw, u.Host, cfg)
	if e != nil {
		raw.Close()
		return nil, e
	}
	raw.SetDeadline(time.Time{})
	client := ssh.NewClient(conn, ch, req)
	fs, e := sftp.NewClient(client)
	if e != nil {
		client.Close()
		return nil, e
	}
	return &SFTP{client, fs}, nil
}
func sp(p string) (string, error) { p, e := clean(p); return "/" + p, e }
func (s *SFTP) List(ctx context.Context, p string) ([]Entry, error) {
	p, e := sp(p)
	if e != nil {
		return nil, e
	}
	rows, e := s.sftp.ReadDirContext(ctx, p)
	if e != nil {
		return nil, e
	}
	out := []Entry{}
	for _, r := range rows {
		if !r.IsDir() && !r.Mode().IsRegular() {
			continue
		}
		out = append(out, entry(path.Join(p, r.Name()), r))
	}
	for i := range out {
		out[i].Path = out[i].Path[1:]
	}
	return out, nil
}
func (s *SFTP) Stat(ctx context.Context, p string) (Entry, error) {
	p, e := sp(p)
	if e != nil {
		return Entry{}, e
	}
	r, e := s.sftp.Lstat(p)
	if os.IsNotExist(e) {
		return Entry{}, ErrMissing
	}
	if e != nil {
		return Entry{}, e
	}
	if !r.IsDir() && !r.Mode().IsRegular() {
		return Entry{}, errors.New("不处理链接或特殊文件")
	}
	return entry(p[1:], r), nil
}
func (s *SFTP) Read(ctx context.Context, p string) (io.ReadCloser, error) {
	if _, e := s.Stat(ctx, p); e != nil {
		return nil, e
	}
	p, e := sp(p)
	if e != nil {
		return nil, e
	}
	return s.sftp.Open(p)
}
func (s *SFTP) Write(ctx context.Context, p string, r io.Reader, size int64) error {
	p, e := sp(p)
	if e != nil {
		return e
	}
	f, e := s.sftp.OpenFile(p, os.O_CREATE|os.O_WRONLY|os.O_TRUNC)
	if e != nil {
		return e
	}
	defer f.Close()
	n, e := io.Copy(f, &contextReader{ctx, r})
	if e != nil {
		return e
	}
	if size >= 0 && n != size {
		return errors.New("SFTP 写入长度不一致")
	}
	return nil
}
func (s *SFTP) Mkdir(ctx context.Context, p string) error {
	p, e := sp(p)
	if e != nil {
		return e
	}
	return s.sftp.Mkdir(p)
}
func (s *SFTP) Commit(ctx context.Context, from, to string) error {
	if _, e := s.Stat(ctx, to); !errors.Is(e, ErrMissing) {
		return fmt.Errorf("目标已存在或不可检查")
	}
	from, e := sp(from)
	if e != nil {
		return e
	}
	to, e = sp(to)
	if e != nil {
		return e
	}
	return s.sftp.Rename(from, to)
}
func (s *SFTP) Rename(ctx context.Context, from, to string) error { return s.Commit(ctx, from, to) }
func (s *SFTP) Delete(ctx context.Context, p string, dir bool) error {
	if dir {
		rows, e := s.List(ctx, p)
		if e != nil {
			return e
		}
		if len(rows) > 0 {
			return errors.New("目录非空")
		}
	}
	p, e := sp(p)
	if e != nil {
		return e
	}
	if dir {
		return s.sftp.RemoveDirectory(p)
	}
	return s.sftp.Remove(p)
}
func (s *SFTP) Close() error { s.sftp.Close(); return s.ssh.Close() }

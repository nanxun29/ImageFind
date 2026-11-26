package transfer

import (
	"bytes"
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"errors"
	"fmt"
	"github.com/pkg/sftp"
	"golang.org/x/crypto/ssh"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"sync"
	"testing"
)

func TestDAVChineseNamesAndNonOverwritingMove(t *testing.T) {
	files := map[string][]byte{"/dav/说明.txt": []byte("中文内容")}
	var mu sync.Mutex
	overwrite := ""
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		defer mu.Unlock()
		user, pass, _ := r.BasicAuth()
		if user != "user" || pass != "secret" {
			w.WriteHeader(401)
			return
		}
		p := r.URL.Path
		switch r.Method {
		case "PROPFIND":
			w.Header().Set("Content-Type", "application/xml")
			w.WriteHeader(207)
			fmt.Fprint(w, `<d:multistatus xmlns:d="DAV:"><d:response><d:href>/dav/</d:href><d:propstat><d:status>HTTP/1.1 200 OK</d:status><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat></d:response>`)
			for name, data := range files {
				u := url.URL{Path: name}
				fmt.Fprintf(w, `<d:response><d:href>%s</d:href><d:propstat><d:status>HTTP/1.1 200 OK</d:status><d:prop><d:resourcetype/><d:getcontentlength>%d</d:getcontentlength></d:prop></d:propstat></d:response>`, u.String(), len(data))
			}
			fmt.Fprint(w, `</d:multistatus>`)
		case "GET":
			if b, ok := files[p]; ok {
				w.Write(b)
			} else {
				w.WriteHeader(404)
			}
		case "PUT":
			files[p], _ = io.ReadAll(r.Body)
			w.WriteHeader(201)
		case "MOVE":
			overwrite = r.Header.Get("Overwrite")
			dest, _ := url.Parse(r.Header.Get("Destination"))
			if _, ok := files[dest.Path]; ok {
				w.WriteHeader(412)
				return
			}
			files[dest.Path] = files[p]
			delete(files, p)
			w.WriteHeader(201)
		case "DELETE":
			delete(files, p)
			w.WriteHeader(204)
		}
	}))
	defer srv.Close()
	p, e := OpenDAV(Connection{URL: srv.URL + "/dav/", Username: "user", Secrets: map[string]string{"password": "secret"}})
	if e != nil {
		t.Fatal(e)
	}
	defer p.Close()
	ctx := context.Background()
	rows, e := p.List(ctx, "")
	if e != nil || len(rows) != 1 || rows[0].Name != "说明.txt" {
		t.Fatalf("list: %v %v", rows, e)
	}
	r, e := p.Read(ctx, rows[0].Path)
	if e != nil {
		t.Fatal(e)
	}
	b, _ := io.ReadAll(r)
	r.Close()
	if string(b) != "中文内容" {
		t.Fatal("read")
	}
	if e = p.Write(ctx, "new.part", bytes.NewReader([]byte("new")), 3); e != nil {
		t.Fatal(e)
	}
	if e = p.Commit(ctx, "new.part", "new.txt"); e != nil {
		t.Fatal(e)
	}
	if overwrite != "F" {
		t.Fatal("MOVE permits overwrite")
	}
	if e = p.Commit(ctx, "new.txt", "说明.txt"); e == nil {
		t.Fatal("overwrote destination")
	}
	if e = p.Delete(ctx, "new.txt", false); e != nil {
		t.Fatal(e)
	}
}
func TestSFTPHostTrustAndRealProtocolIO(t *testing.T) {
	_, private, e := ed25519.GenerateKey(rand.Reader)
	if e != nil {
		t.Fatal(e)
	}
	signer, e := ssh.NewSignerFromKey(private)
	if e != nil {
		t.Fatal(e)
	}
	cfg := &ssh.ServerConfig{PasswordCallback: func(c ssh.ConnMetadata, p []byte) (*ssh.Permissions, error) {
		if c.User() == "user" && string(p) == "secret" {
			return nil, nil
		}
		return nil, errors.New("unauthorized")
	}}
	cfg.AddHostKey(signer)
	serve := func(raw net.Conn) {
		conn, chans, requests, err := ssh.NewServerConn(raw, cfg)
		if err != nil {
			raw.Close()
			return
		}
		defer conn.Close()
		go ssh.DiscardRequests(requests)
		for incoming := range chans {
			if incoming.ChannelType() != "session" {
				incoming.Reject(ssh.UnknownChannelType, "session only")
				continue
			}
			channel, requests, err := incoming.Accept()
			if err != nil {
				return
			}
			for req := range requests {
				var payload struct{ Name string }
				_ = ssh.Unmarshal(req.Payload, &payload)
				if req.Type == "subsystem" && payload.Name == "sftp" {
					req.Reply(true, nil)
					server := sftp.NewRequestServer(channel, sftp.InMemHandler())
					_ = server.Serve()
					_ = server.Close()
					break
				}
				req.Reply(false, nil)
			}
		}
	}
	dial := func(context.Context, string, string) (net.Conn, error) {
		client, server := net.Pipe()
		go serve(bufferedPipe(server))
		return bufferedPipe(client), nil
	}
	connection := Connection{URL: "sftp://test-server:22", Username: "user", Secrets: map[string]string{"password": "secret"}}
	ctx := context.Background()
	if _, e = openSFTP(ctx, connection, dial); e == nil {
		t.Fatal("accepted unknown host")
	}
	connection.HostKey = ssh.FingerprintSHA256(signer.PublicKey())
	p, e := openSFTP(ctx, connection, dial)
	if e != nil {
		t.Fatal(e)
	}
	defer p.Close()
	if e = p.Mkdir(ctx, "目录"); e != nil {
		t.Fatal(e)
	}
	if e = p.Write(ctx, "目录/file.part", strings.NewReader("payload"), 7); e != nil {
		t.Fatal(e)
	}
	if e = p.Commit(ctx, "目录/file.part", "目录/file.txt"); e != nil {
		t.Fatal(e)
	}
	r, e := p.Read(ctx, "目录/file.txt")
	if e != nil {
		t.Fatal(e)
	}
	b, _ := io.ReadAll(r)
	r.Close()
	if string(b) != "payload" {
		t.Fatal("SFTP content mismatch")
	}
	rows, e := p.List(ctx, "目录")
	if e != nil || len(rows) != 1 {
		t.Fatalf("SFTP list %v %v", rows, e)
	}
	if e = p.Delete(ctx, "目录", true); e == nil {
		t.Fatal("deleted nonempty directory")
	}
	if e = p.Delete(ctx, "目录/file.txt", false); e != nil {
		t.Fatal(e)
	}
	if e = p.Delete(ctx, "目录", true); e != nil {
		t.Fatal(e)
	}
}

// SSH writes identification strings before reading its peer's identification.
// Buffer writes as TCP does, so a net.Pipe does not deadlock that handshake.
type bufferedTestConn struct {
	net.Conn
	writes chan []byte
	done   chan struct{}
	once   sync.Once
}

func bufferedPipe(raw net.Conn) *bufferedTestConn {
	c := &bufferedTestConn{Conn: raw, writes: make(chan []byte, 64), done: make(chan struct{})}
	go func() {
		for {
			select {
			case <-c.done:
				return
			case b := <-c.writes:
				if _, err := raw.Write(b); err != nil {
					c.Close()
					return
				}
			}
		}
	}()
	return c
}
func (c *bufferedTestConn) Write(p []byte) (int, error) {
	select {
	case <-c.done:
		return 0, net.ErrClosed
	case c.writes <- append([]byte(nil), p...):
		return len(p), nil
	}
}
func (c *bufferedTestConn) Close() error {
	c.once.Do(func() { close(c.done); c.Conn.Close() })
	return nil
}

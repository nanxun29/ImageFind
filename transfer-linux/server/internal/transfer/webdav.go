package transfer

import (
	"context"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"path"
	"strconv"
	"strings"
	"time"
)

type DAV struct {
	c      Connection
	base   *url.URL
	client *http.Client
}

func OpenDAV(c Connection) (*DAV, error) {
	u, e := url.Parse(c.URL)
	if e != nil {
		return nil, e
	}
	return &DAV{c, u, &http.Client{Timeout: 0, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}}, nil
}
func (d *DAV) address(p string) (string, error) {
	p, e := clean(p)
	if e != nil {
		return "", e
	}
	u := *d.base
	u.Path = strings.TrimRight(u.Path, "/") + "/" + p
	u.RawPath = ""
	return u.String(), nil
}
func (d *DAV) request(ctx context.Context, method, p string, body io.Reader, headers map[string]string) (*http.Response, error) {
	u, e := d.address(p)
	if e != nil {
		return nil, e
	}
	r, e := http.NewRequestWithContext(ctx, method, u, body)
	if e != nil {
		return nil, e
	}
	r.SetBasicAuth(d.c.Username, d.c.Secrets["password"])
	for k, v := range headers {
		r.Header.Set(k, v)
	}
	resp, e := d.client.Do(r)
	if e != nil {
		return nil, e
	}
	if resp.StatusCode == 404 {
		resp.Body.Close()
		return nil, ErrMissing
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		resp.Body.Close()
		return nil, fmt.Errorf("WebDAV 请求失败：HTTP %d", resp.StatusCode)
	}
	return resp, nil
}
func (d *DAV) List(ctx context.Context, p string) ([]Entry, error) {
	r, e := d.request(ctx, "PROPFIND", p, strings.NewReader(`<?xml version="1.0"?><d:propfind xmlns:d="DAV:"><d:allprop/></d:propfind>`), map[string]string{"Depth": "1", "Content-Type": "application/xml"})
	if e != nil {
		return nil, e
	}
	defer r.Body.Close()
	var doc struct {
		Rows []struct {
			Href  string `xml:"href"`
			Props []struct {
				Status string `xml:"status"`
				Prop   struct {
					Type struct {
						Collection *struct{} `xml:"collection"`
					} `xml:"resourcetype"`
					Size     int64  `xml:"getcontentlength"`
					Modified string `xml:"getlastmodified"`
				} `xml:"prop"`
			} `xml:"propstat"`
		} `xml:"response"`
	}
	if e = xml.NewDecoder(io.LimitReader(r.Body, 64<<20)).Decode(&doc); e != nil {
		return nil, e
	}
	current, _ := clean(p)
	base := strings.TrimRight(d.base.Path, "/")
	out := []Entry{}
	for _, row := range doc.Rows {
		u, e := url.Parse(row.Href)
		if e != nil {
			continue
		}
		u = d.base.ResolveReference(u)
		if u.Host != d.base.Host || u.Scheme != d.base.Scheme || !strings.HasPrefix(u.Path, base+"/") {
			continue
		}
		rel, e := clean(strings.TrimPrefix(u.Path, base+"/"))
		parent := path.Dir(rel)
		if parent == "." {
			parent = ""
		}
		if e != nil || rel == current || parent != current {
			continue
		}
		for _, prop := range row.Props {
			if prop.Status != "" && !strings.Contains(prop.Status, " 200 ") {
				continue
			}
			k := kind(path.Base(rel))
			if prop.Prop.Type.Collection != nil {
				k = "folder"
			}
			m, _ := http.ParseTime(prop.Prop.Modified)
			out = append(out, Entry{path.Base(rel), rel, k, prop.Prop.Size, m.UnixMilli()})
			break
		}
	}
	return out, nil
}
func (d *DAV) Stat(ctx context.Context, p string) (Entry, error) {
	p, e := clean(p)
	if e != nil {
		return Entry{}, e
	}
	if p == "" {
		return Entry{Kind: "folder"}, nil
	}
	rows, e := d.List(ctx, path.Dir(p))
	if e != nil {
		return Entry{}, e
	}
	for _, r := range rows {
		if r.Path == p {
			return r, nil
		}
	}
	return Entry{}, ErrMissing
}
func (d *DAV) Read(ctx context.Context, p string) (io.ReadCloser, error) {
	r, e := d.request(ctx, "GET", p, nil, nil)
	if e != nil {
		return nil, e
	}
	return r.Body, nil
}
func (d *DAV) Write(ctx context.Context, p string, body io.Reader, size int64) error {
	u, e := d.address(p)
	if e != nil {
		return e
	}
	r, e := http.NewRequestWithContext(ctx, "PUT", u, &contextReader{ctx, body})
	if e != nil {
		return e
	}
	r.ContentLength = size
	r.SetBasicAuth(d.c.Username, d.c.Secrets["password"])
	r.Header.Set("Content-Type", "application/octet-stream")
	resp, e := d.client.Do(r)
	if e != nil {
		return e
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return fmt.Errorf("WebDAV 写入失败：HTTP %d", resp.StatusCode)
	}
	return nil
}
func (d *DAV) Mkdir(ctx context.Context, p string) error {
	r, e := d.request(ctx, "MKCOL", p, nil, nil)
	if e == nil {
		r.Body.Close()
	}
	return e
}
func (d *DAV) Commit(ctx context.Context, from, to string) error {
	dest, e := d.address(to)
	if e != nil {
		return e
	}
	r, e := d.request(ctx, "MOVE", from, nil, map[string]string{"Destination": dest, "Overwrite": "F"})
	if e == nil {
		r.Body.Close()
	}
	return e
}
func (d *DAV) Rename(ctx context.Context, from, to string) error { return d.Commit(ctx, from, to) }
func (d *DAV) Delete(ctx context.Context, p string, dir bool) error {
	if dir {
		rows, e := d.List(ctx, p)
		if e != nil {
			return e
		}
		if len(rows) > 0 {
			return errors.New("目录非空，已停止删除")
		}
	}
	r, e := d.request(ctx, "DELETE", p, nil, nil)
	if e == nil {
		r.Body.Close()
	}
	return e
}
func (d *DAV) Close() error { d.client.CloseIdleConnections(); return nil }

var _ = strconv.Itoa
var _ = time.Second

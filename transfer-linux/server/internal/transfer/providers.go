package transfer

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"net/url"
	"strings"
	"sync"
)

type Factory struct {
	Store     *Store
	Roots     map[string]string
	SevenZip  string
	archiveMu sync.Mutex
}

func (f *Factory) Open(ctx context.Context, l Location) (Provider, error) {
	if l.Kind == "archive" {
		return f.openArchive(ctx, l)
	}
	if l.Kind == "staged" {
		if !validID(l.Root) {
			return nil, errors.New("无效暂存来源")
		}
		return OpenLocal(f.Store.Dir + "/uploads/" + l.Root + "/files")
	}
	if l.Kind == "local" {
		dir, ok := f.Roots[l.Root]
		if !ok {
			return nil, errors.New("未开放的挂载目录")
		}
		return OpenLocal(dir)
	}
	c, e := f.Store.Connection(l.Connection, true)
	if e != nil {
		return nil, errors.New("连接不存在")
	}
	if l.Identity != "" && l.Identity != c.Identity {
		return nil, errors.New("连接地址或账号已变化，请重新创建任务；来源保留")
	}
	switch c.Type {
	case "webdav":
		return OpenDAV(c)
	case "sftp":
		return OpenSFTP(ctx, c)
	case "smb":
		return OpenSMB(ctx, c)
	case "library":
		return OpenLibrary(ctx, f.Store, c)
	case "cloud139":
		return OpenCloud(ctx, f.Store, c)
	}
	return nil, errors.New("不支持的位置类型")
}
func (f *Factory) Snapshot(l Location) (Location, error) {
	if l.Kind == "staged" && validID(l.Root) {
		return l, nil
	}
	if l.Kind == "local" {
		if _, ok := f.Roots[l.Root]; !ok {
			return l, errors.New("目录未挂载")
		}
		return l, nil
	}
	if l.Kind == "archive" {
		return l, nil
	}
	c, e := f.Store.Connection(l.Connection, false)
	if e != nil {
		return l, e
	}
	if l.Identity != "" && c.Identity != l.Identity {
		return l, errors.New("连接已改变，请重新选择")
	}
	l.Identity = c.Identity
	return l, nil
}
func ValidateConnection(c Connection) error {
	if strings.TrimSpace(c.Name) == "" {
		return errors.New("请输入连接名称")
	}
	u, e := url.Parse(c.URL)
	if e != nil || u.Host == "" || u.User != nil || u.RawQuery != "" || u.Fragment != "" {
		return errors.New("请输入完整地址，账号和密码使用独立字段")
	}
	switch c.Type {
	case "webdav", "library":
		if u.Scheme != "https" && u.Scheme != "http" {
			return errors.New("需要 HTTP 或 HTTPS 地址")
		}
	case "sftp", "smb":
		if u.Scheme != c.Type {
			return errors.New("地址协议与类型不符")
		}
	case "cloud139":
		if c.URL != "https://yun.139.com" {
			return errors.New("网盘地址应为 https://yun.139.com")
		}
	default:
		return errors.New("未知连接类型")
	}
	if c.Type == "smb" && strings.Trim(u.Path, "/") == "" {
		return errors.New("需要共享名")
	}
	return nil
}
func fingerprint(v string) string { h := sha256.Sum256([]byte(v)); return hex.EncodeToString(h[:]) }
func unique(ctx context.Context, p Provider, parent, name, conflict string) (string, bool, error) {
	if e := validateName(name); e != nil {
		return "", false, e
	}
	stem, ext := name, ""
	if i := strings.LastIndex(name, "."); i > 0 {
		stem, ext = name[:i], name[i:]
	}
	for i := 1; i < 100000; i++ {
		n := name
		if i > 1 {
			n = fmt.Sprintf("%s (%d)%s", stem, i, ext)
		}
		dest := join(parent, n)
		var e error
		if lib, ok := p.(*Library); ok {
			rows, err := lib.List(ctx, lib.actual(parent))
			e = err
			if err == nil {
				e = ErrMissing
				for _, row := range rows {
					if row.Name == n {
						e = nil
						break
					}
				}
			}
		} else {
			_, e = p.Stat(ctx, dest)
		}
		if errors.Is(e, ErrMissing) {
			return dest, false, nil
		}
		if e != nil {
			return "", false, e
		}
		if conflict == "skip" {
			return dest, true, nil
		}
	}
	return "", false, errors.New("同名文件过多")
}

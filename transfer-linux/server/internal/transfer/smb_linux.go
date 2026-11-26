//go:build linux && cgo

package transfer

/*
#cgo LDFLAGS: -lsmb2
#include <stdint.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <sys/types.h>
#include <fcntl.h>
#include <smb2/smb2.h>
#include <smb2/libsmb2.h>
typedef struct { char *p; size_t n,cap; } buffer;
static int put(buffer *b,const char *s){size_t n=strlen(s);if(b->n+n+1>b->cap){size_t cap=(b->n+n+1)*2;char *p=realloc(b->p,cap);if(!p)return -1;b->p=p;b->cap=cap;}memcpy(b->p+b->n,s,n+1);b->n+=n;return 0;}
static void quote(buffer *b,const char *s){put(b,"\"");for(const unsigned char *p=(const unsigned char*)s;*p;p++){char x[8];if(*p=='"'||*p=='\\'){x[0]='\\';x[1]=*p;x[2]=0;}else if(*p<32){snprintf(x,sizeof(x),"\\u%04x",*p);}else{x[0]=*p;x[1]=0;}put(b,x);}put(b,"\"");}
static char *directory_json(struct smb2_context *ctx,const char *path){struct smb2dir *d=smb2_opendir(ctx,path);if(!d)return NULL;buffer b={0};put(&b,"[");int first=1;struct smb2dirent *e;while((e=smb2_readdir(ctx,d))){if(!strcmp(e->name,".")||!strcmp(e->name,".."))continue;if(e->st.smb2_type!=SMB2_TYPE_FILE&&e->st.smb2_type!=SMB2_TYPE_DIRECTORY)continue;if(!first)put(&b,",");first=0;put(&b,"{\"name\":");quote(&b,e->name);char temp[200];snprintf(temp,sizeof(temp),",\"size\":%llu,\"modified\":%llu,\"kind\":\"%s\"}",(unsigned long long)e->st.smb2_size,(unsigned long long)e->st.smb2_mtime,e->st.smb2_type==SMB2_TYPE_DIRECTORY?"folder":"file");put(&b,temp);}smb2_closedir(ctx,d);put(&b,"]");return b.p;}
*/
import "C"
import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/url"
	"strings"
	"sync"
	"unsafe"
)

type SMB struct {
	ctx  *C.struct_smb2_context
	mu   sync.Mutex
	base string
}

func ctext(s string) (*C.char, func()) {
	v := C.CString(s)
	return v, func() { C.free(unsafe.Pointer(v)) }
}
func OpenSMB(ctx context.Context, c Connection) (Provider, error) {
	u, e := url.Parse(c.URL)
	if e != nil {
		return nil, e
	}
	share := strings.Split(strings.Trim(u.Path, "/"), "/")[0]
	if share == "" {
		return nil, errors.New("请输入 SMB 共享名")
	}
	native := C.smb2_init_context()
	if native == nil {
		return nil, errors.New("无法创建 SMB 连接")
	}
	parts := strings.Split(strings.Trim(u.Path, "/"), "/")
	base, err := clean(strings.Join(parts[1:], "/"))
	if err != nil {
		C.smb2_destroy_context(native)
		return nil, err
	}
	s := &SMB{ctx: native, base: base}
	C.smb2_set_timeout(native, 15)
	user, freeU := ctext(c.Username)
	defer freeU()
	password, freeP := ctext(c.Secrets["password"])
	defer freeP()
	domain, freeD := ctext(c.Domain)
	defer freeD()
	server := u.Hostname()
	if u.Port() != "" {
		server = net.JoinHostPort(server, u.Port())
	}
	host, freeH := ctext(server)
	defer freeH()
	root, freeR := ctext(share)
	defer freeR()
	C.smb2_set_user(native, user)
	C.smb2_set_password(native, password)
	C.smb2_set_domain(native, domain)
	C.smb2_set_security_mode(native, C.SMB2_NEGOTIATE_SIGNING_ENABLED)
	if c.Encrypt {
		C.smb2_set_seal(native, 1)
	}
	if C.smb2_connect_share(native, host, root, user) < 0 {
		e = s.err()
		C.smb2_destroy_context(native)
		return nil, e
	}
	if e = ctx.Err(); e != nil {
		s.Close()
		return nil, e
	}
	return s, nil
}
func (s *SMB) err() error { return fmt.Errorf("SMB：%s", C.GoString(C.smb2_get_error(s.ctx))) }
func (s *SMB) List(ctx context.Context, p string) ([]Entry, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if e := ctx.Err(); e != nil {
		return nil, e
	}
	p, e := clean(p)
	if e != nil {
		return nil, e
	}
	cp, free := ctext(join(s.base, p))
	defer free()
	data := C.directory_json(s.ctx, cp)
	if data == nil {
		return nil, s.err()
	}
	defer C.free(unsafe.Pointer(data))
	rows := []Entry{}
	if e = json.Unmarshal([]byte(C.GoString(data)), &rows); e != nil {
		return nil, e
	}
	for i := range rows {
		rows[i].Path = join(p, rows[i].Name)
		rows[i].Modified *= 1000
		if rows[i].Kind != "folder" {
			rows[i].Kind = kind(rows[i].Name)
		}
	}
	return rows, nil
}
func (s *SMB) Stat(ctx context.Context, p string) (Entry, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if e := ctx.Err(); e != nil {
		return Entry{}, e
	}
	p, e := clean(p)
	if e != nil {
		return Entry{}, e
	}
	cp, free := ctext(join(s.base, p))
	defer free()
	var st C.struct_smb2_stat_64
	rc := C.smb2_stat(s.ctx, cp, &st)
	if rc == -2 {
		return Entry{}, ErrMissing
	}
	if rc < 0 {
		return Entry{}, s.err()
	}
	k := kind(p)
	if st.smb2_type == C.SMB2_TYPE_DIRECTORY {
		k = "folder"
	} else if st.smb2_type != C.SMB2_TYPE_FILE {
		return Entry{}, errors.New("不处理 SMB 特殊文件")
	}
	parts := strings.Split(p, "/")
	return Entry{Name: parts[len(parts)-1], Path: p, Kind: k, Size: int64(st.smb2_size), Modified: int64(st.smb2_mtime) * 1000}, nil
}

type smbReader struct {
	s    *SMB
	file *C.struct_smb2fh
	ctx  context.Context
}

func (r *smbReader) Read(p []byte) (int, error) {
	r.s.mu.Lock()
	defer r.s.mu.Unlock()
	if e := r.ctx.Err(); e != nil {
		return 0, e
	}
	if len(p) == 0 {
		return 0, nil
	}
	n := C.smb2_read(r.s.ctx, r.file, (*C.uint8_t)(unsafe.Pointer(&p[0])), C.uint32_t(min(len(p), 65536)))
	if n < 0 {
		return 0, r.s.err()
	}
	if n == 0 {
		return 0, io.EOF
	}
	return int(n), nil
}
func (r *smbReader) Close() error {
	r.s.mu.Lock()
	defer r.s.mu.Unlock()
	if r.file != nil {
		C.smb2_close(r.s.ctx, r.file)
		r.file = nil
	}
	return nil
}
func (s *SMB) Read(ctx context.Context, p string) (io.ReadCloser, error) {
	if _, e := s.Stat(ctx, p); e != nil {
		return nil, e
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	p, e := clean(p)
	if e != nil {
		return nil, e
	}
	cp, free := ctext(join(s.base, p))
	defer free()
	f := C.smb2_open(s.ctx, cp, C.O_RDONLY)
	if f == nil {
		return nil, s.err()
	}
	return &smbReader{s, f, ctx}, nil
}
func (s *SMB) Write(ctx context.Context, p string, r io.Reader, size int64) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	p, e := clean(p)
	if e != nil {
		return e
	}
	cp, free := ctext(join(s.base, p))
	defer free()
	f := C.smb2_open(s.ctx, cp, C.O_WRONLY|C.O_CREAT|C.O_TRUNC)
	if f == nil {
		return s.err()
	}
	defer C.smb2_close(s.ctx, f)
	buffer := make([]byte, 65536)
	var total int64
	for {
		if e = ctx.Err(); e != nil {
			return e
		}
		n, err := r.Read(buffer)
		for at := 0; at < n; {
			w := C.smb2_write(s.ctx, f, (*C.uint8_t)(unsafe.Pointer(&buffer[at])), C.uint32_t(n-at))
			if w <= 0 {
				return s.err()
			}
			at += int(w)
			total += int64(w)
		}
		if err == io.EOF {
			break
		}
		if err != nil {
			return err
		}
	}
	if size >= 0 && total != size {
		return errors.New("SMB 写入长度不符")
	}
	return nil
}
func (s *SMB) Mkdir(ctx context.Context, p string) error     { return s.simple(ctx, p, "", "mkdir") }
func (s *SMB) Commit(ctx context.Context, a, b string) error { return s.simple(ctx, a, b, "rename") }
func (s *SMB) Rename(ctx context.Context, a, b string) error { return s.Commit(ctx, a, b) }
func (s *SMB) Delete(ctx context.Context, p string, dir bool) error {
	op := "unlink"
	if dir {
		op = "rmdir"
	}
	return s.simple(ctx, p, "", op)
}
func (s *SMB) simple(ctx context.Context, a, b, op string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if e := ctx.Err(); e != nil {
		return e
	}
	a, e := clean(a)
	if e != nil {
		return e
	}
	b, e = clean(b)
	if e != nil {
		return e
	}
	ca, fa := ctext(join(s.base, a))
	defer fa()
	cb, fb := ctext(join(s.base, b))
	defer fb()
	var rc C.int
	switch op {
	case "rename":
		rc = C.smb2_rename(s.ctx, ca, cb)
	case "mkdir":
		rc = C.smb2_mkdir(s.ctx, ca)
	case "rmdir":
		rc = C.smb2_rmdir(s.ctx, ca)
	default:
		rc = C.smb2_unlink(s.ctx, ca)
	}
	if rc < 0 {
		return s.err()
	}
	return nil
}
func (s *SMB) Close() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.ctx != nil {
		C.smb2_disconnect_share(s.ctx)
		C.smb2_destroy_context(s.ctx)
		s.ctx = nil
	}
	return nil
}

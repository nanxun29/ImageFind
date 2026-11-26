package transfer

import (
	"bytes"
	"context"
	"errors"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

func imageMagic(h []byte) bool {
	return bytes.HasPrefix(h, []byte{255, 216, 255}) || bytes.HasPrefix(h, []byte("\x89PNG\r\n\x1a\n")) || bytes.HasPrefix(h, []byte("GIF8")) || bytes.HasPrefix(h, []byte("BM")) || bytes.HasPrefix(h, []byte("II*\x00")) || bytes.HasPrefix(h, []byte("MM\x00*")) || (len(h) >= 12 && string(h[:4]) == "RIFF" && string(h[8:12]) == "WEBP") || (len(h) >= 12 && string(h[4:8]) == "ftyp" && strings.Contains("heic heix hevc hevx mif1 msf1 heif", string(h[8:12])))
}
func (s *Server) previewImage(w http.ResponseWriter, r *http.Request, p Provider, name string) error {
	ctx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
	defer cancel()
	dir := filepath.Join(s.Store.Dir, "previews")
	if e := os.MkdirAll(dir, 0700); e != nil {
		return e
	}
	if e := spaceCheck(dir, 256<<20); e != nil {
		return e
	}
	in, e := p.Read(ctx, name)
	if e != nil {
		return e
	}
	defer in.Close()
	file, e := os.CreateTemp(dir, "image-")
	if e != nil {
		return e
	}
	defer os.Remove(file.Name())
	defer file.Close()
	header := make([]byte, 32)
	n, e := io.ReadFull(in, header)
	if e != nil && e != io.ErrUnexpectedEOF {
		return e
	}
	if !imageMagic(header[:n]) {
		return errors.New("不支持或已损坏的图片格式")
	}
	if _, e = file.Write(header[:n]); e != nil {
		return e
	}
	nbytes, e := io.Copy(file, io.LimitReader(&contextReader{ctx, in}, 256<<20))
	if e != nil {
		return e
	}
	file.Close()
	if nbytes >= 256<<20 {
		return errors.New("图片超过 256 MiB 预览限制，仍可下载原件")
	}
	identify := exec.CommandContext(ctx, "identify", "-ping", "-format", "%w %h", file.Name()+"[0]")
	identify.Env = append(os.Environ(), "MAGICK_MEMORY_LIMIT=128MiB", "MAGICK_MAP_LIMIT=256MiB", "MAGICK_DISK_LIMIT=512MiB", "MAGICK_THREAD_LIMIT=1")
	size, e := identify.Output()
	if e != nil {
		return errors.New("图片解码失败，仍可下载原件")
	}
	fields := strings.Fields(string(size))
	if len(fields) != 2 {
		return errors.New("图片尺寸无效")
	}
	width, _ := strconv.ParseInt(fields[0], 10, 64)
	height, _ := strconv.ParseInt(fields[1], 10, 64)
	if width <= 0 || height <= 0 || width > 64000000/height {
		return errors.New("图片超过 6400 万像素预览限制")
	}
	convert := exec.CommandContext(ctx, "convert", file.Name()+"[0]", "-auto-orient", "-thumbnail", "2048x2048>", "png:-")
	convert.Env = identify.Env
	image, e := convert.Output()
	if e != nil {
		return errors.New("图片预览生成失败，原件保留")
	}
	w.Header().Set("Content-Type", "image/png")
	_, e = w.Write(image)
	return e
}

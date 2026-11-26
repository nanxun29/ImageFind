package transfer

import (
	"fmt"
	"io"
	"net/http"
	"strconv"
	"strings"
)

// A single byte range also works for archive and remote streams. These sources
// discard the prefix without buffering a whole file into memory or the browser.
func serveStream(w http.ResponseWriter, r *http.Request, src io.Reader, size int64) {
	start, end := int64(0), size-1
	header := r.Header.Get("Range")
	partial := header != "" && r.Header.Get("If-Range") == ""
	invalid := false
	if partial {
		value, ok := strings.CutPrefix(header, "bytes=")
		left, right, cut := strings.Cut(value, "-")
		invalid = !ok || !cut || strings.Contains(value, ",") || size <= 0
		var err error
		if !invalid && left == "" {
			var suffix int64
			suffix, err = strconv.ParseInt(right, 10, 64)
			invalid = err != nil || suffix <= 0
			if suffix < size {
				start = size - suffix
			}
		} else if !invalid {
			start, err = strconv.ParseInt(left, 10, 64)
			invalid = err != nil || start < 0 || start >= size
			if right != "" {
				end, err = strconv.ParseInt(right, 10, 64)
				invalid = invalid || err != nil || end < start
				if end >= size {
					end = size - 1
				}
			}
		}
	}
	if invalid {
		w.Header().Set("Content-Range", fmt.Sprintf("bytes */%d", size))
		w.WriteHeader(http.StatusRequestedRangeNotSatisfiable)
		return
	}
	w.Header().Set("Accept-Ranges", "bytes")
	w.Header().Set("Content-Length", strconv.FormatInt(end-start+1, 10))
	if partial {
		if _, err := io.CopyN(io.Discard, src, start); err != nil {
			http.Error(w, "无法读取请求范围", http.StatusBadGateway)
			return
		}
		w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", start, end, size))
		w.WriteHeader(http.StatusPartialContent)
	}
	if r.Method != "HEAD" {
		_, _ = io.CopyN(w, src, end-start+1)
	}
}

package transfer

import (
	"net/http/httptest"
	"strings"
	"testing"
)

func TestNonSeekableRanges(t *testing.T) {
	for _, tc := range []struct {
		header string
		code   int
		body   string
	}{
		{"", 200, "0123456789"}, {"bytes=2-5", 206, "2345"}, {"bytes=-3", 206, "789"}, {"bytes=8-", 206, "89"}, {"bytes=9-99", 206, "9"}, {"bytes=10-", 416, ""}, {"bytes=5-2", 416, ""}, {"bytes=1-2,4-5", 416, ""}, {"bytes=-0", 416, ""},
	} {
		t.Run(tc.header, func(t *testing.T) {
			r := httptest.NewRequest("GET", "/", nil)
			r.Header.Set("Range", tc.header)
			w := httptest.NewRecorder()
			serveStream(w, r, strings.NewReader("0123456789"), 10)
			if w.Code != tc.code || w.Body.String() != tc.body {
				t.Fatalf("%d %q", w.Code, w.Body.String())
			}
		})
	}
}

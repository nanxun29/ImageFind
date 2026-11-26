//go:build linux

package transfer

import "golang.org/x/sys/unix"

func localWritable(l *Local, path string) bool {
	p, e := l.safe(path)
	if e != nil {
		return false
	}
	f, e := l.root.Open(".")
	if e != nil {
		return false
	}
	defer f.Close()
	return unix.Faccessat(int(f.Fd()), p, unix.W_OK|unix.X_OK, unix.AT_EACCESS) == nil
}

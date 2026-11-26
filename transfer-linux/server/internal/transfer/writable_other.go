//go:build !linux

package transfer

func localWritable(l *Local, path string) bool { _, e := l.safe(path); return e == nil }

//go:build linux

package transfer

import (
	"golang.org/x/sys/unix"
	"os"
	"path"
)

func renameDirectory(root *os.Root, from, to string) error {
	source, e := root.OpenRoot(path.Dir(from))
	if e != nil {
		return e
	}
	defer source.Close()
	target, e := root.OpenRoot(path.Dir(to))
	if e != nil {
		return e
	}
	defer target.Close()
	sourceFD, e := source.Open(".")
	if e != nil {
		return e
	}
	defer sourceFD.Close()
	targetFD, e := target.Open(".")
	if e != nil {
		return e
	}
	defer targetFD.Close()
	return unix.Renameat2(int(sourceFD.Fd()), path.Base(from), int(targetFD.Fd()), path.Base(to), unix.RENAME_NOREPLACE)
}

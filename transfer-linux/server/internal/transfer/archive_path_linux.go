//go:build linux

package transfer

import (
	"os/exec"
	"path"
	"strconv"
)

// The child inherits a rooted parent descriptor, preventing path redirection.
func configureArchiveDirectory(cmd *exec.Cmd, l *Local, name string) (func(), error) {
	parent, err := l.root.OpenRoot(path.Dir(name))
	if err != nil {
		return nil, err
	}
	defer parent.Close()
	dir, err := parent.Open(".")
	if err != nil {
		return nil, err
	}
	fd := 3 + len(cmd.ExtraFiles)
	cmd.ExtraFiles = append(cmd.ExtraFiles, dir)
	for i, arg := range cmd.Args {
		if arg == "--" && i+1 < len(cmd.Args) {
			cmd.Args[i+1] = "/proc/self/fd/" + strconv.Itoa(fd) + "/" + path.Base(name)
			break
		}
	}
	return func() { dir.Close() }, nil
}
func syncLocalDirectory(l *Local, name string) error {
	f, err := l.root.Open(name)
	if err != nil {
		return err
	}
	defer f.Close()
	return f.Sync()
}

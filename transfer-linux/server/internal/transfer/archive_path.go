package transfer

import (
	"os"
	"path/filepath"
)

func archiveWorkingFile(l *Local, relative string) (string, func(), error) {
	p, err := l.safe(relative)
	if err != nil {
		return "", func() {}, err
	}
	return filepath.Join(l.root.Name(), filepath.FromSlash(p)), func() {}, nil
}
func syncLocalFile(l *Local, name string) error {
	f, err := l.root.OpenFile(name, os.O_RDWR, 0)
	if err != nil {
		return err
	}
	defer f.Close()
	return f.Sync()
}

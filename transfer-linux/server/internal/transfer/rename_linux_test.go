//go:build linux

package transfer

import (
	"os"
	"path/filepath"
	"testing"
)

func TestDirectoryRenameCannotEscapeThroughParentLink(t *testing.T) {
	dir, outside := t.TempDir(), t.TempDir()
	os.Mkdir(filepath.Join(dir, "source"), 0700)
	if err := os.Symlink(outside, filepath.Join(dir, "link")); err != nil {
		t.Fatal(err)
	}
	root, err := os.OpenRoot(dir)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	if err = renameDirectory(root, "source", "link/stolen"); err == nil {
		t.Fatal("directory escaped mount root")
	}
	if _, err = os.Stat(filepath.Join(dir, "source")); err != nil {
		t.Fatal("source changed", err)
	}
	if _, err = os.Stat(filepath.Join(outside, "stolen")); !os.IsNotExist(err) {
		t.Fatal("outside directory changed")
	}
	os.Mkdir(filepath.Join(dir, "existing"), 0700)
	if err = renameDirectory(root, "source", "existing"); err == nil {
		t.Fatal("replaced existing directory")
	}
}

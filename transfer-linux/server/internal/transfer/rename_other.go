//go:build !linux

package transfer

import "os"

func renameDirectory(root *os.Root, from, to string) error { return root.Rename(from, to) }

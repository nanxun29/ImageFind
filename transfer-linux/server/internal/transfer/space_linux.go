//go:build linux

package transfer

import (
	"fmt"
	"golang.org/x/sys/unix"
)

func spaceCheck(dir string, needed int64) error {
	var s unix.Statfs_t
	if err := unix.Statfs(dir, &s); err != nil {
		return err
	}
	if uint64(needed) > s.Bavail*uint64(s.Bsize) {
		return fmt.Errorf("暂存空间不足，来源保留")
	}
	return nil
}

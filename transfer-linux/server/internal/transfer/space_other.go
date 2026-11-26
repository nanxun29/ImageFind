//go:build !linux

package transfer

func spaceCheck(string, int64) error { return nil }

//go:build !linux

package transfer

import "os/exec"

func configureArchiveDirectory(*exec.Cmd, *Local, string) (func(), error) { return func() {}, nil }
func syncLocalDirectory(*Local, string) error                             { return nil }

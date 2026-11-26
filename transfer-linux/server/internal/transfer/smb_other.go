//go:build !linux || !cgo

package transfer

import (
	"context"
	"errors"
)

func OpenSMB(context.Context, Connection) (Provider, error) {
	return nil, errors.New("SMB 需要使用包含原生引擎的 Linux Docker 镜像")
}

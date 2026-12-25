package canvas

import (
	"context"
	"errors"
	"io"
)

const LocalVideoLimit int64 = 4 << 30

var ErrLocalLimit = errors.New("视频超过 4 GiB")

type LocalUploadReader struct {
	Ctx   context.Context
	Input io.Reader
}

func (r LocalUploadReader) Read(p []byte) (int, error) {
	if err := r.Ctx.Err(); err != nil {
		return 0, err
	}
	return r.Input.Read(p)
}

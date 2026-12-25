package dl

import (
	"context"
	"errors"
	"io"
	"net/http"
	"sync/atomic"
)

// StreamMedia keeps signed URLs and authorization headers inside the daemon.
// Only the response body reaches the audio decoder. A failed or partial read
// must never publish a shorter transcript.
func (e *Engine) StreamMedia(ctx context.Context, req Request, consume func(io.Reader) error, progress func(int64, int64)) error {
	client, closeClient := e.workerClient()
	defer closeClient()
	for attempt := 0; attempt < 2; attempt++ {
		r, err := http.NewRequestWithContext(ctx, http.MethodGet, req.URL, nil)
		if err != nil {
			return errors.New("无效的音视频地址")
		}
		r.Header = req.Header.Clone()
		resp, err := client.Do(r)
		if err != nil {
			if ctx.Err() != nil {
				return ctx.Err()
			}
			return errors.New("读取音视频失败")
		}
		if resp.StatusCode != 200 {
			resp.Body.Close()
			if attempt == 0 && req.Refresh != nil && (resp.StatusCode == 401 || resp.StatusCode == 403 || resp.StatusCode == 410) {
				req.URL, err = req.Refresh(ctx)
				if err != nil {
					return errors.New("刷新音视频请求失败")
				}
				continue
			}
			return errors.New("音视频请求被拒绝")
		}
		defer resp.Body.Close()
		if resp.ContentLength >= 0 {
			if err := reserveTransfer(ctx, resp.ContentLength); err != nil {
				return err
			}
		}
		stream, cancel := context.WithCancelCause(ctx)
		defer cancel(nil)
		stop := context.AfterFunc(stream, func() { resp.Body.Close() })
		defer stop()
		reader := &mediaReader{ctx: stream, body: resp.Body, total: resp.ContentLength, engine: e, progress: progress}
		go e.watch(stream, cancel, &reader.n)
		err = consume(reader)
		if cause := context.Cause(stream); cause != nil {
			return cause
		}
		if reader.failure != nil {
			return reader.failure
		}
		if err != nil {
			return err
		}
		if !reader.finished || reader.total >= 0 && reader.n.Load() != reader.total {
			return io.ErrUnexpectedEOF
		}
		return nil
	}
	return errors.New("无法读取音视频")
}

type mediaReader struct {
	ctx      context.Context
	body     io.Reader
	n        atomic.Int64
	total    int64
	engine   *Engine
	progress func(int64, int64)
	failure  error
	finished bool
}

func (r *mediaReader) Read(buf []byte) (int, error) {
	n, err := r.body.Read(buf[:min(len(buf), 256<<10)])
	if n > 0 {
		if r.total < 0 {
			if e := reserveTransfer(r.ctx, int64(n)); e != nil {
				r.failure = e
				return 0, e
			}
		}
		if limiter := r.engine.limiter.Load(); limiter != nil {
			if e := limiter.WaitN(r.ctx, n); e != nil {
				r.failure = e
				return 0, e
			}
		}
		r.progress(r.n.Add(int64(n)), r.total)
	}
	if err == io.EOF {
		r.finished = true
	} else if err != nil {
		r.failure = io.ErrUnexpectedEOF
	}
	return n, err
}

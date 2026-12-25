package datasync

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"io"
	"net/http"
	"os"
	"time"
)

var errMissingMarker = errors.New("同步目录缺少 library.json，已暂停写入和删除，请等待目录传输完成")

// Probe with unique disposable names. A 2xx response alone is not proof
// that a proxy forwards either precondition to its storage backend.
func (f *WebDAV) probePublication(ctx context.Context) (bool, error) {
	key := "objects/write-check-" + rand.Text()
	other := key + "-move"
	defer func() {
		cleanup, cancel := context.WithTimeout(context.WithoutCancel(ctx), 5*time.Second)
		defer cancel()
		_ = f.dav.Delete(cleanup, key)
		_ = f.dav.Delete(cleanup, other)
	}()
	put := func(p, body string) error {
		_, err := f.dav.Put(ctx, p, func() (io.ReadCloser, int64, error) {
			return io.NopCloser(bytes.NewReader([]byte(body))), int64(len(body)), nil
		}, "")
		return err
	}
	if err := put(key, "first"); err != nil {
		return false, err
	}
	matches := func(want string) bool {
		body, err := f.open(ctx, key)
		if err != nil {
			return false
		}
		defer body.Close()
		got, err := io.ReadAll(io.LimitReader(body, 32))
		return err == nil && string(got) == want
	}
	err := f.putIfAbsent(ctx, key, []byte("second"))
	conditional := errors.Is(err, os.ErrExist) && matches("first")
	if err != nil && !errors.Is(err, os.ErrExist) {
		return false, err
	}
	if err = put(other, "third"); err != nil {
		return false, err
	}
	resp, err := f.dav.do(ctx, "MOVE", other, nil, 0, map[string]string{"Destination": f.dav.url(key), "Overwrite": "F"})
	if err != nil {
		return false, err
	}
	resp.Body.Close()
	switch resp.StatusCode {
	case http.StatusPreconditionFailed:
		if conditional {
			return matches("first"), nil
		}
		return matches("second"), nil
	case http.StatusNotImplemented, http.StatusMethodNotAllowed:
		return conditional, nil
	default:
		return false, nil
	}
}

// Never read a peer or publish into devices/ on a server without atomic
// create. Independent archives also keep an older copy on a failed PUT.
func (s *Service) backupToDAV(ctx context.Context, c config) (Result, error) {
	var result Result
	f, err := s.folderStorage(c)
	if err != nil {
		return result, err
	}
	defer f.close()
	tmp, err := os.CreateTemp(s.Roots.Data, "backup-*.zip")
	if err != nil {
		return result, err
	}
	defer os.Remove(tmp.Name())
	defer tmp.Close()
	h := sha256.New()
	s.setProgress(&Progress{Step: "创建单向备份"})
	if err = s.writeBackup(ctx, io.MultiWriter(tmp, h), c.Video != nil && *c.Video); err != nil {
		return result, err
	}
	n, err := tmp.Seek(0, io.SeekCurrent)
	if err != nil {
		return result, err
	}
	if _, err = tmp.Seek(0, io.SeekStart); err != nil {
		return result, err
	}
	key := "backups/" + c.DeviceID + "/" + time.Now().UTC().Format("20060102T150405") + "-" + rand.Text() + ".zip"
	if err = f.put(ctx, key, tmp); err != nil {
		return result, err
	}
	body, err := f.open(ctx, key)
	if err != nil {
		return result, err
	}
	defer body.Close()
	if err = copyVerified(ctx, io.Discard, body, n, hex.EncodeToString(h.Sum(nil))); err != nil {
		return result, err
	}
	return Result{Uploaded: 1, Bytes: n}, nil
}

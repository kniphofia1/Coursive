package datasync

import (
	"bytes"
	"compress/gzip"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/walkerkiller/coursive/daemon/internal/cloudsync"
	"io"
	"net/http"
	"net/url"
	"os"
	"strings"
	"time"
)

// CloudTransport uses the same immutable object and causal manifest model
// as folder replicas. Each instance belongs to a single attempt.
type CloudTransport struct {
	endpoint, token string
	pinCompression  bool
	client          *http.Client
	revisions       map[string]string
	round           *cloudRound
}

func (s *Service) cloudStorage(c config, token string) (*folderStorage, error) {
	u, err := url.Parse(c.URL)
	if err != nil || token == "" || c.User == "" || strings.ContainsAny(token, "\r\n") || (u.Scheme != "https" && u.Hostname() != "127.0.0.1" && u.Hostname() != "localhost" && u.Hostname() != "::1") {
		return nil, errors.New("请填写 HTTPS 云服务地址、账号和访问令牌")
	}
	hc := http.Client{Timeout: 30 * time.Minute}
	if s.HC != nil {
		hc = *s.HC
	}
	if c.TLSPin != "" {
		if u.Scheme != "https" {
			return nil, errors.New("指纹配对需要 HTTPS")
		}
		hc.Transport, err = cloudsync.Pinned(c.TLSPin)
		if err != nil {
			return nil, err
		}
	}
	hc.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	key := sum([]byte(c.User + "\x00" + c.Folder))
	return &folderStorage{&CloudTransport{pinCompression: c.TLSPin != "", endpoint: c.URL + "v1/" + key + "/", token: token, client: &hc, revisions: map[string]string{}}}, nil
}

func (f *CloudTransport) close() { f.client.CloseIdleConnections() }
func (f *CloudTransport) request(ctx context.Context, method, p string, r io.Reader, condition string) (*http.Response, error) {
	req, err := http.NewRequestWithContext(ctx, method, f.endpoint+p, r)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+f.token)
	conditionalRead := method == "GET" && condition != ""
	if condition == "*" || conditionalRead {
		req.Header.Set("If-None-Match", condition)
	} else if condition != "" {
		req.Header.Set("If-Match", condition)
	}
	if method == "PUT" && strings.HasPrefix(p, "devices/") && f.pinCompression {
		var compressed bytes.Buffer
		writer, _ := gzip.NewWriterLevel(&compressed, gzip.BestSpeed)
		if _, err = io.Copy(writer, r); err != nil {
			return nil, err
		}
		if err = writer.Close(); err != nil {
			return nil, err
		}
		req.Body = io.NopCloser(&compressed)
		req.ContentLength = int64(compressed.Len())
		req.Header.Set("Content-Encoding", "gzip")
	}
	resp, err := f.client.Do(req)
	if err != nil {
		return nil, err
	}
	if conditionalRead && resp.StatusCode == http.StatusNotModified {
		if resp.Header.Get("ETag") != condition {
			resp.Body.Close()
			return nil, ErrChanged
		}
		return resp, nil
	}
	if resp.StatusCode >= 200 && resp.StatusCode < 300 {
		return resp, nil
	}
	resp.Body.Close()
	switch resp.StatusCode {
	case 404:
		return nil, os.ErrNotExist
	case 412:
		if condition == "*" {
			return nil, os.ErrExist
		}
		return nil, ErrChanged
	case 401, 403:
		return nil, errors.New("云端授权无效，请更新访问令牌")
	default:
		return nil, fmt.Errorf("云端暂时不可用（HTTP %d）", resp.StatusCode)
	}
}
func (f *CloudTransport) list(ctx context.Context, name string) ([]string, error) {
	resp, err := f.request(ctx, "GET", "?list="+name, nil, "")
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	var names []string
	err = json.NewDecoder(io.LimitReader(resp.Body, folderRecordLimit)).Decode(&names)
	return names, err
}
func (f *CloudTransport) rootNames(ctx context.Context) ([]string, error) { return f.list(ctx, "root") }
func (f *CloudTransport) devices(ctx context.Context) ([]string, error) {
	if f.round == nil {
		return f.list(ctx, "devices")
	}
	var names []string
	for p := range f.round.heads {
		names = append(names, strings.TrimPrefix(p, "devices/"))
	}
	return names, nil
}
func (f *CloudTransport) open(ctx context.Context, p string) (io.ReadCloser, error) {
	if !validFolderPath(p) {
		return nil, errLineage
	}
	if f.round != nil && strings.HasPrefix(p, "devices/") {
		return f.fetchHead(ctx, p)
	}
	var tag string
	if f.round != nil && f.round.boot.body != nil && p == "objects/"+f.round.boot.hash {
		tag = `"` + f.round.boot.hash + `"`
	}
	resp, err := f.request(ctx, "GET", p, nil, tag)
	if err != nil {
		return nil, err
	}
	if resp.StatusCode == http.StatusNotModified {
		resp.Body.Close()
		// fetchRecord checks the digest on cached and downloaded bytes alike.
		return io.NopCloser(bytes.NewReader(f.round.boot.body)), nil
	}
	if !strings.HasPrefix(p, "objects/") {
		tag := resp.Header.Get("ETag")
		if tag == "" {
			resp.Body.Close()
			return nil, ErrChanged
		}
		if old := f.revisions[p]; old != "" && old != tag {
			resp.Body.Close()
			return nil, ErrChanged
		}
		f.revisions[p] = tag
	}
	return resp.Body, nil
}
func (f *CloudTransport) create(ctx context.Context, p string, b []byte) error {
	return f.write(ctx, p, bytes.NewReader(b), "*")
}
func (f *CloudTransport) put(ctx context.Context, p string, r io.Reader) error {
	tag := f.revisions[p]
	if tag == "" {
		tag = "*"
	}
	err := f.write(ctx, p, r, tag)
	if errors.Is(err, os.ErrExist) && strings.HasPrefix(p, "objects/") {
		return nil
	}
	return err
}
func (f *CloudTransport) write(ctx context.Context, p string, r io.Reader, tag string) error {
	if !validFolderPath(p) {
		return errLineage
	}
	var b []byte
	if f.round != nil && !strings.HasPrefix(p, "objects/") {
		var err error
		b, err = io.ReadAll(io.LimitReader(r, folderRecordLimit+1))
		if err != nil {
			return err
		}
		if int64(len(b)) > folderRecordLimit {
			return errLineage
		}
		r = bytes.NewReader(b)
	}
	body := r
	if _, ok := r.(*os.File); ok {
		body = io.NopCloser(r)
	}
	resp, err := f.request(ctx, "PUT", p, body, tag)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if !strings.HasPrefix(p, "objects/") {
		f.revisions[p] = resp.Header.Get("ETag")
		if f.round != nil {
			return f.observe(p, b, resp.Header.Get("X-Previous-Cursor"), resp.Header.Get("X-Cursor"))
		}
	}
	return nil
}

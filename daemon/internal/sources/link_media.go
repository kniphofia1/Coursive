package sources

import (
	"context"
	"crypto/sha256"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"time"
)

const (
	MaxLinkAudioBytes int64 = 256 << 20
	MaxLinkVideoBytes int64 = 2 << 30
)

// Fetch only from the declared origin. Neither redirects nor player-supplied
// authorization headers may move a provider credential to another endpoint.
func (p *Provider) OpenLink(ctx context.Context, a *Address, span string) (*http.Response, error) {
	if a == nil || !p.approvedHost(a.URL) || a.ExpiresAt > 0 && a.ExpiresAt <= time.Now().Unix() {
		return nil, errorf(KindInvalid, "无法使用该来源的媒体地址，请重新解析")
	}
	req, e := http.NewRequestWithContext(ctx, http.MethodGet, a.URL, nil)
	if e != nil {
		return nil, errorf(KindInvalid, "无法解析媒体地址")
	}
	req.Header = a.Header()
	req.Header.Del("Range")
	if span != "" {
		req.Header.Set("Range", span)
	}
	client := http.Client{CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	res, e := client.Do(req)
	if e != nil {
		return nil, errorf(KindUnavailable, "无法连接媒体服务器，请检查网络")
	}
	if res.StatusCode == 200 || span != "" && res.StatusCode == 206 {
		return res, nil
	}
	res.Body.Close()
	switch res.StatusCode {
	case 429:
		return nil, errorf(KindRateLimited, "无法读取媒体，请稍后重试")
	case 401, 403:
		return nil, errorf(KindAuthRequired, "无法读取媒体，请检查来源登录")
	}
	return nil, errorf(KindUnavailable, "无法读取媒体")
}

func (p *Provider) download(ctx context.Context, a *Address, out io.Writer, maxBytes int64) (string, error) {
	res, e := p.OpenLink(ctx, a, "")
	if e != nil {
		return "", e
	}
	defer res.Body.Close()
	sum := sha256.New()
	n, e := io.Copy(io.MultiWriter(out, sum), io.LimitReader(res.Body, maxBytes+1))
	if e != nil || n == 0 || n > maxBytes || res.ContentLength >= 0 && n != res.ContentLength {
		return "", errorf(KindUnavailable, "无法完整读取媒体或文件过大")
	}
	return fmt.Sprintf("%x", sum.Sum(nil)), nil
}

func (p *Provider) DownloadAudio(ctx context.Context, a *Address, out io.Writer) error {
	_, e := p.download(ctx, a, out, MaxLinkAudioBytes)
	return e
}

func (p *Provider) cachePath(ref string) string {
	return filepath.Join(filepath.Dir(p.DataDir), "video", fmt.Sprintf("%x.mp4", sha256.Sum256([]byte(ref))))
}

// CacheVideo is called only after explicit opt-in. Publish by atomic rename
// after checking the bytes on disk. Readers match against the card's digest.
func (p *Provider) CacheVideo(ctx context.Context, m ResolvedLink) (string, error) {
	path := p.cachePath(m.MediaRef)
	dir := filepath.Dir(path)
	failure := errorf(KindUnavailable, "无法缓存视频，请检查存储空间")
	if os.MkdirAll(dir, 0700) != nil {
		return "", failure
	}
	f, e := os.CreateTemp(dir, ".partial-")
	if e != nil {
		return "", failure
	}
	defer os.Remove(f.Name())
	digest, e := p.download(ctx, m.Video, f, MaxLinkVideoBytes)
	closeErr := f.Close()
	if e != nil {
		return "", e
	}
	if closeErr != nil {
		return "", failure
	}
	verified, err := verifiedVideo(f.Name(), digest)
	if err != nil {
		return "", failure
	}
	verified.Close()
	if ctx.Err() != nil || os.Rename(f.Name(), path) != nil {
		return "", failure
	}
	return digest, nil
}

func verifiedVideo(path, digest string) (*os.File, error) {
	invalid := errorf(KindUnavailable, "无法校验本地视频，请重新导入")
	f, e := os.Open(path)
	if e != nil {
		return nil, invalid
	}
	sum := sha256.New()
	n, e := io.Copy(sum, io.LimitReader(f, MaxLinkVideoBytes+1))
	if e == nil && n > 0 && n <= MaxLinkVideoBytes && fmt.Sprintf("%x", sum.Sum(nil)) == digest {
		if _, err := f.Seek(0, io.SeekStart); err == nil {
			return f, nil
		}
	}
	f.Close()
	return nil, invalid
}

func (p *Provider) CachedVideo(ref, digest string) (*os.File, error) {
	if !p.ImportsLinks() || len(digest) != 64 {
		return nil, errorf(KindInvalid, "无效视频标识")
	}
	path := p.cachePath(ref)
	// A player seeks with many Range requests. Rehash once per file identity,
	// size, mtime and digest. Always serve the same file handle we verified.
	f, e := os.Open(path)
	if e == nil {
		info, err := f.Stat()
		p.mu.Lock()
		cached := p.verified
		p.mu.Unlock()
		if err == nil && cached != nil && cached.digest == digest && os.SameFile(info, cached.info) && info.Size() == cached.info.Size() && info.ModTime() == cached.info.ModTime() {
			return f, nil
		}
		f.Close()
	}
	f, e = verifiedVideo(path, digest)
	if e != nil {
		return nil, e
	}
	if info, err := f.Stat(); err == nil {
		p.mu.Lock()
		p.verified = &cachedFile{info, digest}
		p.mu.Unlock()
	}
	return f, nil
}

type cachedFile struct {
	info   os.FileInfo
	digest string
}

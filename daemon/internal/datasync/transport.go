package datasync

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
	"io"
	"net/http"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"strings"
	"time"
)

// Transport operates on one exchange root. The engine owns paths, manifests,
// object verification and publication order across all implementations.
type Transport interface {
	create(context.Context, string, []byte) error
	open(context.Context, string) (io.ReadCloser, error)
	put(context.Context, string, io.Reader) error
	devices(context.Context) ([]string, error)
	close()
}
type folderStorage struct{ Transport }
type LocalFolder struct{ root *os.Root }
type WebDAV struct{ dav *Client }
type AndroidSAF struct {
	remote, token string
	hc            *http.Client
}

func (f *LocalFolder) close() { f.root.Close() }
func (f *WebDAV) close()      {}
func (f *AndroidSAF) close()  {}

type uploadProbeKey struct{}

// uploadProbe marks reads that only ask whether an upload is still needed.
// The SAF bridge may answer their misses from its throttled index, while
// other reads rescan the folder so objects written elsewhere are found.
func uploadProbe(ctx context.Context) context.Context {
	return context.WithValue(ctx, uploadProbeKey{}, true)
}

func validFolderPath(p string) bool {
	return p != "" && path.Clean(p) == p && !strings.HasPrefix(p, "/") && !strings.Contains(p, "\\") && p != ".." && !strings.HasPrefix(p, "../")
}
func (f *folderStorage) get(ctx context.Context, p string) ([]byte, error) {
	r, e := f.open(ctx, p)
	if e != nil {
		return nil, e
	}
	defer r.Close()
	b, err := io.ReadAll(io.LimitReader(r, folderRecordLimit+1))
	if err == nil && int64(len(b)) > folderRecordLimit {
		return nil, fmt.Errorf("同步清单超过 32 MiB：%s", p)
	}
	return b, err
}
func (f *LocalFolder) open(ctx context.Context, p string) (io.ReadCloser, error) {
	if !validFolderPath(p) {
		return nil, errors.New("同步路径无效")
	}
	return f.root.Open(filepath.FromSlash(p))
}
func (f *WebDAV) open(ctx context.Context, p string) (io.ReadCloser, error) {
	if !validFolderPath(p) {
		return nil, errors.New("同步路径无效")
	}
	rc, _, err := f.dav.Get(ctx, p)
	if errors.Is(err, ErrNotFound) {
		return nil, os.ErrNotExist
	}
	return rc, err
}
func (f *AndroidSAF) open(ctx context.Context, p string) (io.ReadCloser, error) {
	if !validFolderPath(p) {
		return nil, errors.New("同步路径无效")
	}
	u := f.remote + "/file?path=" + url.QueryEscape(p)
	if ctx.Value(inspectExchange{}) != nil {
		u += "&inspect=1"
	}
	if ctx.Value(uploadProbeKey{}) != nil {
		u += "&probe=1"
	}
	req, e := http.NewRequestWithContext(ctx, "GET", u, nil)
	if e != nil {
		return nil, e
	}
	req.Header.Set("Authorization", "Bearer "+f.token)
	resp, e := f.request(req)
	if e != nil {
		return nil, e
	}
	if resp.StatusCode != 200 {
		resp.Body.Close()
		if resp.StatusCode == 404 {
			return nil, os.ErrNotExist
		}
		return nil, fmt.Errorf("文件夹授权不可用（HTTP %d），请重新选择文件夹", resp.StatusCode)
	}
	return resp.Body, nil

}
func (f *LocalFolder) put(ctx context.Context, p string, r io.Reader) error {
	if !validFolderPath(p) {
		return errors.New("同步路径无效")
	}
	if e := f.root.MkdirAll(filepath.FromSlash(path.Dir(p)), 0700); e != nil {
		return e
	}
	return filecommit.Replace(f.root, filepath.FromSlash(p), r, 0600)
}
func (f *WebDAV) put(ctx context.Context, p string, r io.Reader) error {
	if !validFolderPath(p) {
		return errors.New("同步路径无效")
	}
	size := int64(-1)
	switch v := r.(type) {
	case *bytes.Reader:
		size = int64(v.Len())
	case *bytes.Buffer:
		size = int64(v.Len())
	case *os.File:
		if st, err := v.Stat(); err == nil {
			if off, err := v.Seek(0, io.SeekCurrent); err == nil {
				size = st.Size() - off
			}
		}
	}
	hash, object := strings.CutPrefix(p, "objects/")
	if object && (size < 0 || !digestOK(hash)) {
		return errors.New("无法验证同步对象的大小或哈希")
	}
	if e := f.dav.MkdirAll(ctx, parent(p)); e != nil {
		return e
	}
	used := false
	_, e := f.dav.Put(ctx, p, func() (io.ReadCloser, int64, error) {
		if used {
			seeker, ok := r.(io.Seeker)
			if !ok {
				return nil, 0, errors.New("同步写入无法重试，请稍后重试")
			}
			if _, e := seeker.Seek(0, io.SeekStart); e != nil {
				return nil, 0, e
			}
		}
		used = true
		return io.NopCloser(r), size, nil
	}, "")
	// A successful PUT alone cannot attest to the bytes stored. Check the
	// immutable object before allowing a manifest to reference its digest.
	if e != nil || !object {
		return e
	}
	// Another upgrader may be streaming the same digest in place. Only
	// re-read the object, never replay the PUT or accept a partial hash.
	return verifyObjectPublication(ctx, size, func() error {
		stored, err := f.open(ctx, p)
		if err != nil {
			return err
		}
		defer stored.Close()
		return copyVerified(ctx, io.Discard, stored, size, hash)
	})
}
func (f *AndroidSAF) put(ctx context.Context, p string, r io.Reader) error {
	return f.write(ctx, p, r, false)
}
func (f *AndroidSAF) write(ctx context.Context, p string, r io.Reader, create bool) error {
	if !validFolderPath(p) {
		return errors.New("同步路径无效")
	}
	req, e := http.NewRequestWithContext(ctx, "PUT", f.remote+"/file?path="+url.QueryEscape(p), r)
	if e != nil {
		return e
	}
	if create {
		req.Header.Set("If-None-Match", "*")
	}
	if file, ok := r.(*os.File); ok {
		if st, err := file.Stat(); err == nil {
			off, _ := file.Seek(0, io.SeekCurrent)
			req.ContentLength = st.Size() - off
		}
	}
	req.Header.Set("Authorization", "Bearer "+f.token)
	resp, e := f.request(req)
	if e != nil {
		return e
	}
	defer resp.Body.Close()
	if create && resp.StatusCode == http.StatusPreconditionFailed {
		return os.ErrExist
	}
	if resp.StatusCode != 200 {
		return fmt.Errorf("文件夹写入失败（HTTP %d），请检查授权", resp.StatusCode)
	}
	return nil

}
func (f *LocalFolder) devices(ctx context.Context) ([]string, error) {
	d, e := f.root.Open("devices")
	if os.IsNotExist(e) {
		return nil, nil
	}
	if e != nil {
		return nil, e
	}
	defer d.Close()
	names, e := d.Readdirnames(-1)
	return names, e
}
func (f *WebDAV) devices(ctx context.Context) ([]string, error) {
	list, e := f.dav.List(ctx, "devices")
	if errors.Is(e, ErrNotFound) {
		return nil, nil
	}
	if e != nil {
		return nil, e
	}
	names := make([]string, 0, len(list))
	for _, x := range list {
		if !x.Dir {
			names = append(names, x.Name)
		}
	}
	return names, nil
}
func (f *AndroidSAF) devices(ctx context.Context) ([]string, error) {
	endpoint := f.remote + "/list?path=devices"
	if ctx.Value(inspectExchange{}) != nil {
		endpoint += "&inspect=1"
	}
	req, e := http.NewRequestWithContext(ctx, "GET", endpoint, nil)
	if e != nil {
		return nil, e
	}
	req.Header.Set("Authorization", "Bearer "+f.token)
	resp, e := f.request(req)
	if e != nil {
		return nil, e
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return nil, errors.New("无法读取授权文件夹，请重新授权")
	}
	var names []string
	e = json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&names)
	return names, e

}
func (s *Service) folderStorage(c config) (*folderStorage, error) {

	if c.URL != "" {
		pass := ""
		if c.Pass != "" {
			if s.Unseal == nil {
				return nil, errStoredPassword
			}
			var e error
			if pass, e = s.Unseal(c.Pass); e != nil || pass == "" {
				return nil, errStoredPassword
			}
		}
		if c.Kind == "cloud" {
			return s.cloudStorage(c, pass)
		}
		dav, e := s.client(c.URL, c.Folder, c.User, pass)
		if e != nil {
			return nil, e
		}
		return &folderStorage{&WebDAV{dav}}, nil
	}
	if c.BridgeURL != "" {
		u, e := url.Parse(c.BridgeURL)
		if e != nil || u.Scheme != "http" || u.Hostname() != "127.0.0.1" || u.Port() == "" || u.Path != "" || u.User != nil || u.RawQuery != "" || u.Fragment != "" || c.BridgeToken == "" {
			return nil, errors.New("安卓目录桥接地址无效")
		}
		if s.Unseal == nil {
			return nil, errors.New("缺少本机凭证解密器")
		}
		token, e := s.Unseal(c.BridgeToken)
		if e != nil {
			return nil, e
		}
		return &folderStorage{&AndroidSAF{strings.TrimRight(c.BridgeURL, "/"), token, &http.Client{Timeout: 10 * time.Minute, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}}}, nil
	}
	if s.AcquireFolder != nil {
		path, release, err := s.AcquireFolder(c.LocalFolder)
		if err != nil {
			return nil, err
		}
		storage, err := s.localStorage(path)
		if err != nil {
			release()
			return nil, err
		}
		return &folderStorage{&leasedFolder{storage.Transport, release}}, nil
	}
	return s.localStorage(c.LocalFolder)
}

type leasedFolder struct {
	Transport
	release func()
}

func (f *leasedFolder) close() {
	f.Transport.close()
	f.release()
}

func (s *Service) localStorage(path string) (*folderStorage, error) {
	abs, e := filepath.Abs(path)
	if e != nil {
		return nil, e
	}
	real, e := filepath.EvalSymlinks(abs)
	st, statErr := os.Lstat(abs)
	if e != nil || statErr != nil || !st.IsDir() || st.Mode()&os.ModeSymlink != 0 {
		return nil, errors.New("请选择本机普通目录，不支持符号链接")
	}
	for _, root := range []string{s.Roots.Library, s.Roots.Data} {
		r, err := filepath.EvalSymlinks(root)
		if err != nil {
			return nil, fmt.Errorf("工作目录不可用 %s：%w", root, err)
		}
		if real == r || strings.HasPrefix(real, r+string(os.PathSeparator)) || strings.HasPrefix(r, real+string(os.PathSeparator)) {
			return nil, errors.New("同步目录必须与工作库和私有配置目录分开")
		}
	}
	root, e := os.OpenRoot(real)
	if e != nil {
		return nil, e
	}
	return &folderStorage{&LocalFolder{root}}, nil
}

func (f *LocalFolder) create(ctx context.Context, p string, b []byte) error {
	if !validFolderPath(p) {
		return errors.New("无效的同步路径")
	}
	if err := f.root.MkdirAll(filepath.FromSlash(path.Dir(p)), 0700); err != nil {
		return err
	}
	return filecommit.Create(f.root, filepath.FromSlash(p), bytes.NewReader(b), 0600)
}
func (f *WebDAV) create(ctx context.Context, p string, b []byte) error {
	if !validFolderPath(p) {
		return errors.New("无效的同步路径")
	}
	if parent(p) != "" {
		if e := f.dav.MkdirAll(ctx, parent(p)); e != nil {
			return e
		}
	}
	// Mapping and manifest objects are shared across upgrade proposals.
	// An unconditional in-place rewrite could truncate a peer's active GET.
	if digest, object := strings.CutPrefix(p, "objects/"); object && sum(b) != digest {
		return errObjectMismatch
	}
	return f.createBootstrap(ctx, p, b)
}

func (f *WebDAV) putIfAbsent(ctx context.Context, p string, b []byte) error {
	_, err := f.dav.Put(ctx, p, func() (io.ReadCloser, int64, error) { return io.NopCloser(bytes.NewReader(b)), int64(len(b)), nil }, "*")
	if errors.Is(err, ErrChanged) {
		return os.ErrExist
	}
	return err
}

// Some DAV servers ignore If-None-Match on PUT. Publish a complete
// immutable record with a non-overwriting MOVE so a late writer cannot
// truncate it. Temporary names are neither device manifests nor digests.
func (f *WebDAV) createBootstrap(ctx context.Context, p string, b []byte) error {
	tmp := p + "." + rand.Text() + ".tmp"
	if err := f.putIfAbsent(ctx, tmp, b); err != nil {
		return err
	}
	moved := false
	defer func() {
		if !moved {
			cleanup, cancel := context.WithTimeout(context.WithoutCancel(ctx), 5*time.Second)
			defer cancel()
			_ = f.dav.Delete(cleanup, tmp)
		}
	}()
	resp, err := f.dav.do(ctx, "MOVE", tmp, nil, 0, map[string]string{
		"Destination": f.dav.url(p), "Overwrite": "F",
	})
	if err != nil {
		return err
	}
	switch resp.StatusCode {
	case http.StatusCreated, http.StatusNoContent, http.StatusOK:
		resp.Body.Close()
		moved = true
		return nil
	case http.StatusPreconditionFailed:
		resp.Body.Close()
		return os.ErrExist
	case http.StatusMethodNotAllowed, http.StatusNotImplemented:
		resp.Body.Close()
		// Fall back only after proving the server honors If-None-Match
		// on our disposable file. Never probe on the live election.
		if err := f.putIfAbsent(ctx, tmp, b); !os.IsExist(err) {
			if err != nil {
				return err
			}
			return errLineage
		}
		return f.putIfAbsent(ctx, p, b)
	default:
		return failed("MOVE", p, resp)
	}
}

func (f *AndroidSAF) create(ctx context.Context, p string, b []byte) error {
	return f.write(ctx, p, bytes.NewReader(b), true)
}

var errBridge = errors.New("同步文件夹连接已断开，正在重新连接")

func (f *AndroidSAF) request(req *http.Request) (*http.Response, error) {
	resp, err := f.hc.Do(req)
	if err != nil {
		if req.Context().Err() != nil {
			return nil, req.Context().Err()
		}
		return nil, errBridge
	}
	if resp.StatusCode == http.StatusUnauthorized {
		resp.Body.Close()
		return nil, errBridge
	}
	return resp, nil
}

// One listing per round avoids thousands of negative GETs when seeding a
// new tree. Positive hits still require digest verification before use.
func (f *AndroidSAF) objects(ctx context.Context) (map[string]bool, error) {
	req, err := http.NewRequestWithContext(ctx, "GET", f.remote+"/list?path=objects", nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+f.token)
	resp, err := f.request(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode == 400 || resp.StatusCode == 404 {
		return nil, nil
	}
	if resp.StatusCode != 200 {
		return nil, errors.New("无法读取授权文件夹，请重新授权")
	}
	var names []string
	if err = json.NewDecoder(io.LimitReader(resp.Body, folderRecordLimit)).Decode(&names); err != nil {
		return nil, err
	}
	known := map[string]bool{}
	for _, h := range names {
		if !digestOK(h) {
			return nil, errObjectMismatch
		}
		known[h] = true
	}
	return known, nil
}

// Keep the authorization lease alive while using the retained directory.
// Other transports have no local filesystem metadata contract.
func (f *folderStorage) localFolder() *LocalFolder {
	t := f.Transport
	if leased, ok := t.(*leasedFolder); ok {
		t = leased.Transport
	}
	local, _ := t.(*LocalFolder)
	return local
}

func (f *LocalFolder) version(name string) (fileVersion, error) {
	if !validFolderPath(name) {
		return fileVersion{}, os.ErrInvalid
	}
	name = filepath.FromSlash(name)
	fi, err := f.root.Lstat(name)
	if err != nil {
		return fileVersion{}, err
	}
	if !fi.Mode().IsRegular() {
		return fileVersion{}, fmt.Errorf("同步路径不是普通文件：%s", name)
	}
	return versionOf(f.root, name, fi), nil
}

// SAF names are hints only. Positive hits are still read and verified by
// objectInventory because a document provider can replace files externally.
func (f *AndroidSAF) probeBatch(ctx context.Context, files map[string]File, hashes map[string]string) (map[string]bool, error) {
	present := map[string]bool{}
	batch := map[string]int64{}
	flush := func() error {
		if len(batch) == 0 {
			return nil
		}
		data, _ := json.Marshal(batch)
		req, e := http.NewRequestWithContext(ctx, "POST", f.remote+"/missing", bytes.NewReader(data))
		if e != nil {
			return e
		}
		req.Header.Set("Authorization", "Bearer "+f.token)
		resp, e := f.request(req)
		if e != nil {
			return e
		}
		defer resp.Body.Close()
		if resp.StatusCode == 400 || resp.StatusCode == 404 || resp.StatusCode == 405 {
			return errors.ErrUnsupported
		}
		if resp.StatusCode != 200 {
			return errBridge
		}
		var missing []string
		if json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&missing) != nil || missing == nil {
			return errObjectMismatch
		}
		for _, h := range missing {
			if _, ok := batch[h]; !ok {
				return errObjectMismatch
			}
			delete(batch, h)
		}
		for h := range batch {
			present[h] = true
		}
		clear(batch)
		return nil
	}
	for p, v := range files {
		batch[hashes[p]] = v.Size
		if len(batch) == 4096 {
			if e := flush(); errors.Is(e, errors.ErrUnsupported) {
				return f.objects(ctx)
			} else if e != nil {
				return nil, e
			}
		}
	}
	if e := flush(); errors.Is(e, errors.ErrUnsupported) {
		return f.objects(ctx)
	} else if e != nil {
		return nil, e
	}
	return present, nil
}

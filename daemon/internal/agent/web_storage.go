package agent

import (
	"bytes"
	"errors"
	"io"
	"io/fs"
	"os"
	"path"
	"strings"
	"sync"
	"syscall"

	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

// HostStorage presents stable virtual names to WebKit across reinstalls.
// Library mutations go through the existing daemon operations and approvals.
type HostStorage struct {
	agent, library, bundled *os.Root
	mu                      sync.RWMutex
}

func OpenHostStorage(agentDir, libraryDir, bundledDir string) (*HostStorage, error) {
	if err := os.MkdirAll(agentDir, 0700); err != nil {
		return nil, err
	}
	s := new(HostStorage)
	for _, item := range []struct {
		dir string
		out **os.Root
	}{{agentDir, &s.agent}, {libraryDir, &s.library}, {bundledDir, &s.bundled}} {
		root, err := os.OpenRoot(item.dir)
		if err != nil {
			s.Close()
			return nil, err
		}
		*item.out = root
	}
	return s, nil
}

func (s *HostStorage) Close() {
	for _, r := range []*os.Root{s.agent, s.library, s.bundled} {
		if r != nil {
			r.Close()
		}
	}
}

type fileRequest struct {
	Op        string `json:"op"`
	Path      string `json:"path"`
	To        string `json:"to"`
	Bytes     []byte `json:"bytes"`
	Exclusive bool   `json:"exclusive"`
	Recursive bool   `json:"recursive"`
	Offset    int64  `json:"offset"`
	Length    *int64 `json:"length"`
}

func (s *HostStorage) locate(p string, write bool) (*os.Root, string, error) {
	if !strings.HasPrefix(p, "/") || path.Clean(p) != p || strings.ContainsAny(p, "\\\x00") {
		return nil, "", fs.ErrPermission
	}
	area, name, _ := strings.Cut(p[1:], "/")
	if name == "" {
		name = "."
	}
	if !fs.ValidPath(name) || write && (area != "agent" || name == ".") {
		return nil, "", fs.ErrPermission
	}
	switch area {
	case "agent":
		return s.agent, name, nil
	case "library":
		return s.library, name, nil
	case "bundled":
		return s.bundled, name, nil
	default:
		return nil, "", fs.ErrPermission
	}
}

const hostFileLimit = 16 << 20

func (s *HostStorage) apply(q fileRequest) (any, error) {
	read := q.Op == "read" || q.Op == "list" || q.Op == "stat"
	root, name, err := s.locate(q.Path, !read)
	if err != nil {
		return nil, err
	}
	if read {
		s.mu.RLock()
		defer s.mu.RUnlock()
	} else {
		s.mu.Lock()
		defer s.mu.Unlock()
	}
	switch q.Op {
	case "read":
		f, err := root.Open(name)
		if err != nil {
			return nil, err
		}
		defer f.Close()
		info, err := f.Stat()
		if err != nil {
			return nil, err
		}
		if !info.Mode().IsRegular() {
			return nil, fs.ErrInvalid
		}
		if q.Offset < 0 || q.Offset > info.Size() {
			return nil, fs.ErrInvalid
		}
		n := info.Size() - q.Offset
		if q.Length != nil {
			if *q.Length < 0 {
				return nil, fs.ErrInvalid
			}
			n = min(n, *q.Length)
		}
		if n > hostFileLimit {
			return nil, syscall.EFBIG
		}
		return io.ReadAll(io.NewSectionReader(f, q.Offset, n))
	case "list":
		f, err := root.Open(name)
		if err != nil {
			return nil, err
		}
		defer f.Close()
		list, err := f.ReadDir(65537)
		if err != nil && !errors.Is(err, io.EOF) {
			return nil, err
		}
		if len(list) > 65536 {
			return nil, syscall.EFBIG
		}
		type entry struct {
			Name string `json:"name"`
			Dir  bool   `json:"dir"`
			File bool   `json:"file"`
			Link bool   `json:"link"`
		}
		out := make([]entry, 0, len(list))
		for _, e := range list {
			out = append(out, entry{e.Name(), e.IsDir(), e.Type().IsRegular(), e.Type()&fs.ModeSymlink != 0})
		}
		return out, nil
	case "stat":
		i, err := root.Lstat(name)
		if err != nil {
			return nil, err
		}
		return map[string]any{"size": i.Size(), "mtimeMs": i.ModTime().UnixMilli(), "dir": i.IsDir(), "file": i.Mode().IsRegular(), "link": i.Mode()&fs.ModeSymlink != 0}, nil
	case "write":
		if len(q.Bytes) > hostFileLimit {
			return nil, syscall.EFBIG
		}
		if q.Exclusive {
			return nil, filecommit.Create(root, name, bytes.NewReader(q.Bytes), 0600)
		}
		return nil, filecommit.PrivateBytes(root, name, q.Bytes)
	case "append":
		if len(q.Bytes) > hostFileLimit {
			return nil, syscall.EFBIG
		}
		f, err := root.OpenFile(name, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0600)
		if err != nil {
			return nil, err
		}
		_, err = f.Write(q.Bytes)
		if err == nil {
			err = f.Sync()
		}
		return nil, errors.Join(err, f.Close())
	case "mkdir":
		if q.Recursive {
			return nil, root.MkdirAll(name, 0700)
		}
		return nil, root.Mkdir(name, 0700)
	case "remove":
		if q.Recursive {
			return nil, root.RemoveAll(name)
		}
		return nil, root.Remove(name)
	case "rename":
		target, dest, err := s.locate(q.To, true)
		if err != nil || root != target {
			return nil, fs.ErrPermission
		}
		return nil, root.Rename(name, dest)
	default:
		return nil, fs.ErrInvalid
	}
}

func fileCode(err error) string {
	switch {
	case errors.Is(err, fs.ErrPermission):
		return "EACCES"
	case errors.Is(err, fs.ErrNotExist):
		return "ENOENT"
	case errors.Is(err, fs.ErrExist):
		return "EEXIST"
	case errors.Is(err, syscall.ENOTDIR):
		return "ENOTDIR"
	case errors.Is(err, syscall.ENOTEMPTY):
		return "ENOTEMPTY"
	case errors.Is(err, syscall.EFBIG):
		return "EFBIG"
	case errors.Is(err, fs.ErrInvalid):
		return "EINVAL"
	default:
		return "EIO"
	}
}

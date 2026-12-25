package cloudsync

import (
	"bytes"
	"encoding/json"
	"errors"
	"io/fs"
	"net/http"
	"os"
	"strconv"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

type revision struct {
	Tag string
	At  int64
}

// One writer per namespace. Keep only the current head for each device.
// A manifest contains its causal frontier, so intermediate heads can coalesce.
type namespaceState struct {
	Cursor int64
	Heads  map[string]revision
	notify chan struct{}
	inline *InlineAppend
}

func (s *namespaceState) update(name, tag string) {
	if s.Heads[name].Tag == tag {
		return
	}
	s.Cursor = max(s.Cursor+1, time.Now().UnixMicro())
	s.Heads[name] = revision{tag, s.Cursor}
	close(s.notify)
	s.notify = make(chan struct{})
}

// With h.mu held, recover the gap between publishing a head and checkpointing
// its cursor. Reads (including a failed preflight) never initialize storage.
func (h *Handler) state(prefix string) (*namespaceState, error) {
	if s := h.states[prefix]; s != nil {
		return s, nil
	}
	s := &namespaceState{Heads: map[string]revision{}, notify: make(chan struct{})}
	b, err := h.Root.ReadFile(prefix + "/.heads.json")
	if err == nil {
		if json.Unmarshal(b, s) != nil || s.Heads == nil || s.Cursor < 0 {
			return nil, fs.ErrInvalid
		}
	} else if !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	entries, err := fs.ReadDir(h.Root.FS(), prefix+"/devices")
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	names := []string{"library.json"}
	for _, entry := range entries {
		if name := "devices/" + entry.Name(); resource.MatchString(name) {
			names = append(names, name)
		}
	}
	for _, name := range names {
		data, e := h.Root.ReadFile(prefix + "/" + name)
		if errors.Is(e, os.ErrNotExist) && name == "library.json" {
			continue
		}
		if e != nil {
			return nil, e
		}
		s.update(name, etag(data))
	}
	for name := range s.Heads {
		if !resource.MatchString(name) {
			return nil, fs.ErrInvalid
		}
		if _, err := h.Root.Stat(prefix + "/" + name); err != nil {
			return nil, err
		}
	}
	if h.states == nil {
		h.states = map[string]*namespaceState{}
	}
	h.states[prefix] = s
	return s, nil
}

func (h *Handler) commit(w http.ResponseWriter, prefix, name string, prior, b []byte) {
	s, err := h.state(prefix)
	if err != nil {
		w.WriteHeader(500)
		return
	}
	before, tag := s.Cursor, etag(b)
	if s.Heads[name].Tag != tag {
		if filecommit.Replace(h.Root, prefix+"/"+name, bytes.NewReader(b), 0600) != nil {
			w.WriteHeader(500)
			return
		}
		s.update(name, tag)
		s.inline = h.inlineAppend(prefix, name, before, prior, b)
	}
	index, _ := json.Marshal(s)
	if filecommit.Replace(h.Root, prefix+"/.heads.json", bytes.NewReader(index), 0600) != nil {
		w.WriteHeader(500)
		return
	}
	w.Header().Set("X-Previous-Cursor", strconv.FormatInt(before, 10))
	w.Header().Set("X-Cursor", strconv.FormatInt(s.Cursor, 10))
	w.Header().Set("ETag", tag)
	w.WriteHeader(201)
}

func (h *Handler) changes(w http.ResponseWriter, r *http.Request, prefix string) {
	after, err := strconv.ParseInt(r.URL.Query().Get("after"), 10, 64)
	if err != nil || after < 0 {
		w.WriteHeader(400)
		return
	}
	wait := r.URL.Query().Get("wait") == "1"
	inline := wait && r.URL.Query().Get("inline") == "1"
	for {
		h.mu.Lock()
		s, err := h.state(prefix)
		if err != nil {
			h.mu.Unlock()
			w.WriteHeader(500)
			return
		}
		if after > s.Cursor {
			h.mu.Unlock()
			w.WriteHeader(409)
			return
		}
		if !wait || s.Cursor > after {
			cursor := s.Cursor
			heads := map[string]string{}
			for name, head := range s.Heads {
				if head.At > after {
					heads[name] = head.Tag
				}
			}
			reply := map[string]any{"version": 1, "cursor": cursor, "heads": heads, "envelope": nil}
			if inline && s.inline != nil && s.inline.Before == after {
				reply["inline"] = s.inline
			}
			h.mu.Unlock()
			w.Header().Set("Content-Type", "application/json")
			// Version 1 is plaintext. A later envelope needs explicit negotiation.
			json.NewEncoder(w).Encode(reply)
			return
		}
		signal := s.notify
		h.mu.Unlock()
		select {
		case <-r.Context().Done():
			return
		case <-time.After(20 * time.Second):
		case <-signal:
		}
		wait = false
	}
}

func (h *Handler) missing(w http.ResponseWriter, r *http.Request, prefix string) {
	var request map[string]int64
	if json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<20)).Decode(&request) != nil || len(request) > 4096 || request == nil {
		w.WriteHeader(400)
		return
	}
	missing := []string{}
	// Pin the namespace directory once per batch. Avoid resolving the same
	// two parents for every hash, and never follow an object symlink.
	objects, err := h.Root.OpenRoot(prefix + "/objects")
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		w.WriteHeader(409)
		return
	}
	if objects != nil {
		defer objects.Close()
	}
	for hash, size := range request {
		if !namespace.MatchString(hash) || size < 0 {
			w.WriteHeader(400)
			return
		}
		if objects == nil {
			missing = append(missing, hash)
			continue
		}
		info, err := objects.Lstat(hash)
		if errors.Is(err, os.ErrNotExist) {
			missing = append(missing, hash)
			continue
		}
		if err != nil || !info.Mode().IsRegular() || info.Size() != size {
			w.WriteHeader(409)
			return
		}
	}
	w.Header().Set("Content-Type", "application/json")
	json.NewEncoder(w).Encode(missing)
}

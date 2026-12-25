// Package cloudsync implements the local, single-account HTTP replica.
// Deploy a separate root and access token per owner.
package cloudsync

import (
	"compress/gzip"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net/http"
	"os"
	"path"
	"regexp"
	"strings"
	"sync"

	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

type Handler struct {
	Root   *os.Root
	Token  string
	mu     sync.Mutex
	states map[string]*namespaceState
}

var namespace = regexp.MustCompile("^[a-f0-9]{64}$")
var resource = regexp.MustCompile(`^(library[.]json|devices/[a-f0-9]{1,64}[.]json|objects/[a-f0-9]{64})$`)

func (h *Handler) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if h.Token == "" || subtle.ConstantTimeCompare([]byte(r.Header.Get("Authorization")), []byte("Bearer "+h.Token)) != 1 {
		w.WriteHeader(401)
		return
	}
	prefix, name, ok := strings.Cut(strings.TrimPrefix(r.URL.Path, "/v1/"), "/")
	if !strings.HasPrefix(r.URL.Path, "/v1/") || !ok || !namespace.MatchString(prefix) {
		w.WriteHeader(400)
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	if r.Method == "GET" && name == "changes" {
		h.changes(w, r, prefix)
		return
	}
	if r.Method == "POST" && name == "missing" {
		h.missing(w, r, prefix)
		return
	}
	if r.Header.Get("X-Coursive-Envelope") != "" {
		w.WriteHeader(415)
		return
	}
	if r.Method == "GET" && name == "" {
		dir := prefix
		switch r.URL.Query().Get("list") {
		case "devices":
			dir += "/devices"
		case "objects":
			dir += "/objects"
		case "root":
		default:
			w.WriteHeader(400)
			return
		}
		entries, err := fs.ReadDir(h.Root.FS(), dir)
		if err != nil && !errors.Is(err, os.ErrNotExist) {
			w.WriteHeader(500)
			return
		}
		names := []string{}
		for _, e := range entries {
			if !strings.HasPrefix(e.Name(), ".") {
				names = append(names, e.Name())
			}
		}
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(names)
		return
	}
	if !resource.MatchString(name) {
		w.WriteHeader(400)
		return
	}
	file := prefix + "/" + name
	object := strings.HasPrefix(name, "objects/")
	if r.Method == "GET" {
		f, err := h.Root.Open(file)
		if errors.Is(err, os.ErrNotExist) {
			w.WriteHeader(404)
			return
		}
		if err != nil {
			w.WriteHeader(500)
			return
		}
		defer f.Close()
		if object {
			tag := `"` + path.Base(name) + `"`
			if r.Header.Get("If-None-Match") == tag {
				// An object name alone cannot prove that the stored bytes survived.
				hash := sha256.New()
				n, err := io.Copy(hash, io.LimitReader(f, (32<<20)+1))
				if err != nil || n > 32<<20 {
					w.WriteHeader(http.StatusInternalServerError)
					return
				}
				if fmt.Sprintf("%x", hash.Sum(nil)) == path.Base(name) {
					w.Header().Set("ETag", tag)
					w.WriteHeader(http.StatusNotModified)
					return
				}
				if _, err := f.Seek(0, io.SeekStart); err != nil {
					w.WriteHeader(http.StatusInternalServerError)
					return
				}
			}
			w.Header().Set("ETag", tag)
			io.Copy(w, f)
			return
		}
		b, err := io.ReadAll(io.LimitReader(f, 32<<20+1))
		if err != nil || len(b) > 32<<20 {
			w.WriteHeader(500)
			return
		}
		w.Header().Set("ETag", etag(b))
		if len(b) > 1024 && strings.Contains(r.Header.Get("Accept-Encoding"), "gzip") {
			w.Header().Set("Content-Encoding", "gzip")
			gz, _ := gzip.NewWriterLevel(w, gzip.BestSpeed)
			defer gz.Close()
			gz.Write(b)
			return
		}
		w.Write(b)
		return
	}
	if r.Method != "PUT" {
		w.WriteHeader(405)
		return
	}
	if err := h.Root.MkdirAll(path.Dir(file), 0700); err != nil {
		w.WriteHeader(500)
		return
	}
	if object {
		h.object(w, r, file)
		return
	}
	body := http.MaxBytesReader(w, r.Body, 34<<20)
	if r.Header.Get("Content-Encoding") == "gzip" {
		gz, e := gzip.NewReader(body)
		if e != nil {
			w.WriteHeader(400)
			return
		}
		defer gz.Close()
		body = gz
	}
	b, err := io.ReadAll(http.MaxBytesReader(w, body, 32<<20))
	if err != nil || !json.Valid(b) {
		w.WriteHeader(400)
		return
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	prior, err := h.Root.ReadFile(file)
	if errors.Is(err, os.ErrNotExist) {
		if r.Header.Get("If-None-Match") != "*" {
			w.WriteHeader(412)
			return
		}
	} else if err != nil {
		w.WriteHeader(500)
		return
	} else if r.Header.Get("If-Match") != etag(prior) {
		w.WriteHeader(412)
		return
	}
	h.commit(w, prefix, name, prior, b)
}

func etag(b []byte) string { return fmt.Sprintf(`"%x"`, sha256.Sum256(b)) }

func (h *Handler) object(w http.ResponseWriter, r *http.Request, file string) {
	if r.Header.Get("If-None-Match") != "*" {
		w.WriteHeader(412)
		return
	}
	temp, err := os.CreateTemp(h.Root.Name(), ".incoming-")
	if err != nil {
		w.WriteHeader(500)
		return
	}
	defer os.Remove(temp.Name())
	defer temp.Close()
	hash := sha256.New()
	if _, err = io.Copy(io.MultiWriter(hash, temp), http.MaxBytesReader(w, r.Body, 4<<30)); err != nil || fmt.Sprintf("%x", hash.Sum(nil)) != path.Base(file) {
		w.WriteHeader(400)
		return
	}
	if _, err = temp.Seek(0, io.SeekStart); err != nil {
		w.WriteHeader(500)
		return
	}
	err = filecommit.Create(h.Root, file, temp, 0600)
	if errors.Is(err, os.ErrExist) {
		w.WriteHeader(412)
		return
	}
	if err != nil {
		w.WriteHeader(500)
		return
	}
	w.WriteHeader(201)
}

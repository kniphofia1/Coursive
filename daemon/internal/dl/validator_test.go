package dl

import (
	"bytes"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestRangeResumeRequiresRevision(t *testing.T) {
	const current = "new-data"
	for _, tc := range []struct {
		name, etag, part, wantRange string
		position                    int64
	}{
		{"absent partial", "", "old-data", "bytes=0-7", 4},
		{"absent complete", "", "old-data", "bytes=0-7", 8},
		{"weak partial", `W/"file"`, "old-data", "bytes=0-7", 4},
		{"strong partial", `"file|1"`, "new-xxxx", "bytes=4-7", 4},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var mu sync.Mutex
			var ranges []string
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if tc.etag != "" {
					w.Header().Set("ETag", tc.etag)
				}
				if h := r.Header.Get("Range"); h != "bytes=0-0" {
					mu.Lock()
					ranges = append(ranges, h)
					mu.Unlock()
				}
				http.ServeContent(w, r, "clip", time.Time{}, bytes.NewReader([]byte(current)))
			}))
			defer srv.Close()
			dest := filepath.Join(t.TempDir(), "clip")
			st := state{Total: 8, Validator: tc.etag + "|", Segments: []*segment{{End: 7, Pos: tc.position}}}
			checkpoint, err := json.Marshal(st)
			if err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(dest+".part", []byte(tc.part), 0600); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(dest+".part.json", checkpoint, 0600); err != nil {
				t.Fatal(err)
			}
			e := New(srv.Client().Transport, Options{MaxConns: 3, MinChunk: 2})
			if err := e.Fetch(t.Context(), Request{URL: srv.URL, Dest: dest}, nil); err != nil {
				t.Fatal(err)
			}
			got, err := os.ReadFile(dest)
			mu.Lock()
			defer mu.Unlock()
			if err != nil || string(got) != current || len(ranges) != 1 || ranges[0] != tc.wantRange {
				t.Fatalf("payload %q, requests %v, expected %s, error %v", got, ranges, tc.wantRange, err)
			}
		})
	}
}

// The signed source may have changed between attempts. Neither response
// offers a validator, so bytes from the first one cannot form a prefix.
func TestUnvalidatedRangeRestartsAfterTruncation(t *testing.T) {
	var first atomic.Bool
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Range") != "bytes=0-0" && first.CompareAndSwap(false, true) {
			w.Header().Set("Content-Range", "bytes 0-7/8")
			w.Header().Set("Content-Length", "8")
			w.WriteHeader(http.StatusPartialContent)
			w.Write([]byte("old-"))
			return
		}
		http.ServeContent(w, r, "clip", time.Time{}, bytes.NewReader([]byte("new-data")))
	}))
	defer srv.Close()
	dest := filepath.Join(t.TempDir(), "clip")
	e := New(srv.Client().Transport, Options{MaxConns: 1, Retries: 1})
	if err := e.Fetch(t.Context(), Request{URL: srv.URL, Dest: dest}, nil); err != nil {
		t.Fatal(err)
	}
	if got, err := os.ReadFile(dest); err != nil || string(got) != "new-data" {
		t.Fatalf("combined two revisions, got %q (%v)", got, err)
	}

	// Retrying the complete request costs another prefix. An automatic
	// transfer allowance for exactly one file must not cover those bytes.
	first.Store(false)
	dest = filepath.Join(t.TempDir(), "limited")
	if err := e.Fetch(WithTransferBudget(t.Context(), 8), Request{URL: srv.URL, Dest: dest}, nil); !errors.Is(err, ErrReviewDownloadSize) {
		t.Fatalf("retry exceeded the transfer budget: %v", err)
	}
	if _, err := os.Stat(dest); !os.IsNotExist(err) {
		t.Fatal("published a partial file", err)
	}
}

// HTTP dates have second precision. Equal modification times and lengths
// do not prove that a saved prefix belongs to the representation served now.
func TestLastModifiedAloneCannotResumeSameSecondReplacement(t *testing.T) {
	mod := time.Unix(1730000000, 0).UTC()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.ServeContent(w, r, "clip", mod, bytes.NewReader([]byte("new-data")))
	}))
	defer srv.Close()
	dest := filepath.Join(t.TempDir(), "clip")
	st := state{Total: 8, Validator: "|" + mod.Format(http.TimeFormat), Segments: []*segment{{End: 7, Pos: 4}}}
	checkpoint, err := json.Marshal(st)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(dest+".part", []byte("old-xxxx"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(dest+".part.json", checkpoint, 0600); err != nil {
		t.Fatal(err)
	}
	e := New(srv.Client().Transport, Options{MaxConns: 2, MinChunk: 4})
	if err := e.Fetch(t.Context(), Request{URL: srv.URL, Dest: dest}, nil); err != nil {
		t.Fatal(err)
	}
	if got, err := os.ReadFile(dest); err != nil || string(got) != "new-data" {
		t.Fatalf("mixed same-second replacements, got %q (%v)", got, err)
	}
}

func TestStrongETagStillPartitionsRanges(t *testing.T) {
	var first, second atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.Header.Get("Range") {
		case "bytes=0-3":
			first.Add(1)
		case "bytes=4-7":
			second.Add(1)
		}
		w.Header().Set("ETag", `"file|1"`)
		http.ServeContent(w, r, "clip", time.Unix(1730000000, 0), bytes.NewReader([]byte("new-data")))
	}))
	defer srv.Close()
	dest := filepath.Join(t.TempDir(), "clip")
	e := New(srv.Client().Transport, Options{MaxConns: 2, MinChunk: 4})
	if err := e.Fetch(t.Context(), Request{URL: srv.URL, Dest: dest}, nil); err != nil {
		t.Fatal(err)
	}
	if got, err := os.ReadFile(dest); err != nil || string(got) != "new-data" || first.Load() != 1 || second.Load() != 1 {
		t.Fatalf("payload %q, first %d, second %d, error %v", got, first.Load(), second.Load(), err)
	}
}

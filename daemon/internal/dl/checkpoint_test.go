package dl

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestCorruptCheckpointCannotPublishHoles(t *testing.T) {
	const want = "abcdefgh"
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("ETag", `"one"`)
		http.ServeContent(w, r, "recording", time.Time{}, bytes.NewReader([]byte(want)))
	}))
	defer server.Close()
	for _, segments := range [][]*segment{{{Start: 1, End: 7, Pos: 8}}, {{Start: 0, End: 7, Pos: 9}}, {{Start: 0, End: 6, Pos: 7}, {Start: 5, End: 7, Pos: 8}}, {nil}} {
		dest := filepath.Join(t.TempDir(), "recording")
		stateJSON, err := json.Marshal(state{Total: 8, Validator: `"one"|`, Segments: segments})
		if err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(dest+".part.json", stateJSON, 0600); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(dest+".part", make([]byte, len(want)), 0600); err != nil {
			t.Fatal(err)
		}
		if err := New(server.Client().Transport, Options{MaxConns: 1}).Fetch(t.Context(), Request{Dest: dest, URL: server.URL}, nil); err != nil {
			t.Fatal(err)
		}
		b, err := os.ReadFile(dest)
		if err != nil || string(b) != want {
			t.Errorf("published unverified bytes %q (%v)", b, err)
		}
	}
}
func TestRejectMisplacedPartialContent(t *testing.T) {
	for _, header := range []string{"bytes 0-3/8", "bytes 1-4/9", "bytes 1-4/92233720368547758080", "bytes 1-2/8"} {
		server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Content-Range", header)
			w.WriteHeader(206)
			w.Write([]byte("xxxx"))
		}))
		f, err := os.CreateTemp(t.TempDir(), "data")
		if err != nil {
			t.Fatal(err)
		}
		j := &job{url: server.URL, e: New(server.Client().Transport, Options{}), f: f, st: state{Total: 8, Validator: "|"}}
		s := &segment{Start: 1, Pos: 1, End: 4}
		err = j.stream(t.Context(), server.Client(), s, 1, 4)
		f.Close()
		server.Close()
		if err == nil || s.Pos != 1 {
			t.Errorf("accepted %q with incompatible body", header)
		}
	}
}

func TestCheckpointDoesNotFollowSharedScratchName(t *testing.T) {
	dest := filepath.Join(t.TempDir(), "recording")
	victim := dest + ".other"
	if err := os.WriteFile(victim, []byte("keep"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(victim, dest+".part.json.tmp"); err != nil {
		t.Skip(err)
	}
	f, err := os.Create(dest + ".part")
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	j := &job{f: f, req: Request{Dest: dest}, st: state{Total: 1, Segments: []*segment{{Start: 0, End: 0}}}}
	j.checkpoint()
	if b, err := os.ReadFile(victim); err != nil || string(b) != "keep" {
		t.Fatal("checkpoint truncated an unrelated file")
	}
	if fi, err := os.Lstat(dest + ".part.json"); err != nil || !fi.Mode().IsRegular() {
		t.Fatal("missing regular checkpoint")
	}
}

func TestPartialResponseMatchesOpaqueValidator(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("ETag", `"a|b"`)
		http.ServeContent(w, r, "clip", time.Time{}, bytes.NewReader([]byte("abcd")))
	}))
	defer srv.Close()
	f, err := os.CreateTemp(t.TempDir(), "response")
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	j := &job{url: srv.URL, e: New(srv.Client().Transport, Options{}), f: f, st: state{Total: 4, Validator: `"a|b"|`}}
	s := &segment{End: 3}
	if err = j.stream(t.Context(), srv.Client(), s, 0, 3); err != nil {
		t.Fatal(err)
	}
	j.st.Validator = `"changed"|`
	s.Pos = 0
	if err = j.stream(t.Context(), srv.Client(), s, 0, 3); err == nil || s.Pos != 0 {
		t.Fatal("accepted another revision")
	}
}

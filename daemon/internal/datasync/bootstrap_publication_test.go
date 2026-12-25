package datasync

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"testing"
	"time"
)

const legacyNote = "library/notes/old.md"
const nativeNote = "library/" + testContent + "note.md"

func noteMapping() MigrationMap {
	return MigrationMap{Library: testLineage, Paths: map[string]Route{
		legacyNote: {Target: nativeNote, Before: sum([]byte("old")), After: sum([]byte("note")), Size: 4},
	}}
}

func bootstrapFixture(t *testing.T) (*Service, *folderStorage, folderMarker, MigrationMap, folderManifest) {
	t.Helper()
	s, _ := folderFixture(t)
	f, err := s.localStorage(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(f.close)
	marker := folderMarker{ID: testLineage}
	mapping := noteMapping()
	boot := folderManifest{Format: folderFormat, Version: folderVersion, Library: testLineage, Device: "111111111111", Files: map[string]folderEntry{}}
	if err = s.publishBootstrap(t.Context(), f, marker, mapping, boot); err != nil {
		t.Fatal(err)
	}
	marker, err = readMarker(t.Context(), f)
	if err != nil {
		t.Fatal(err)
	}
	return s, f, marker, mapping, boot
}

// A concurrent create won after our empty probe. Both records are valid
// independently, but adopting a different pair would advance the wrong base.
func TestBootstrapRejectsConflictingPublication(t *testing.T) {
	for _, field := range []string{"mapping", "manifest"} {
		t.Run(field, func(t *testing.T) {
			s, f, _, mapping, boot := bootstrapFixture(t)
			if field == "mapping" {
				delete(mapping.Paths, legacyNote)
			} else {
				boot.Device = "222222222222"
			}
			err := s.publishBootstrap(t.Context(), f, folderMarker{ID: testLineage}, mapping, boot)
			if !errors.Is(err, errLineage) {
				t.Fatalf("accepted different %s: %v", field, err)
			}
		})
	}
}

func TestBootstrapChecksSharedRoutes(t *testing.T) {
	s, f, marker, _, _ := bootstrapFixture(t)
	local := noteMapping()
	s.Mapping = &local
	for _, field := range []string{"target", "before", "after", "size"} {
		t.Run(field, func(t *testing.T) {
			route := noteMapping().Paths[legacyNote]
			switch field {
			case "target":
				route.Target += ".other"
			case "before":
				route.Before = sum(nil)
			case "after":
				route.After = sum(nil)
			case "size":
				route.Size++
			}
			local.Paths[legacyNote] = route
			if _, _, err := s.bootstrapRecords(t.Context(), f, marker); !errors.Is(err, errLineage) {
				t.Fatalf("accepted different %s: %v", field, err)
			}
		})
	}
	delete(local.Paths, legacyNote)
	local.Paths["library/local.md"] = Route{Target: nativeNote + ".local", Before: sum(nil), After: sum(nil)}
	if _, _, err := s.bootstrapRecords(t.Context(), f, marker); err != nil {
		t.Fatalf("independent routes: %v", err)
	}
}

type interruptPublication struct {
	Transport
	at      string
	failure error
}

func (f interruptPublication) create(ctx context.Context, p string, b []byte) error {
	if p == f.at {
		return f.failure
	}
	return f.Transport.create(ctx, p, b)
}

func (f interruptPublication) put(ctx context.Context, p string, r io.Reader) error {
	if p == f.at {
		return f.failure
	}
	return f.Transport.put(ctx, p, r)
}

func TestBootstrapInterruptedPublication(t *testing.T) {
	for _, mode := range []string{"new", "before proposal", "after proposal"} {
		t.Run(mode, func(t *testing.T) {
			ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
			defer cancel()
			s, root := folderFixture(t)
			dir := t.TempDir()
			configureTest(t, s, dir)
			writeFolderTest(t, root, testContent+"note.md", "note")
			f, err := s.localStorage(dir)
			if err != nil {
				t.Fatal(err)
			}
			defer f.close()
			base := filepath.Join(s.Roots.Data, s.cfg.baseName(testLineage))
			marker := filepath.Join(dir, "library.json")
			proposal := "devices/" + sum([]byte("bootstrap:" + testLineage))[:24] + ".json"
			at := "library.json"
			if mode != "new" {
				mapping := noteMapping()
				s.Mapping = &mapping
				original, _ := json.Marshal(folderMarker{Format: folderFormat, ID: testLineage, Version: 4})
				writeFolderTest(t, dir, "library.json", string(original))
				writeFolderTest(t, s.Roots.Data, filepath.Base(base), `{"version":4,"library":"`+testLineage+`","files":{}}`)
				if mode == "before proposal" {
					at = proposal
				}
			}
			var oldMarker, oldBase []byte
			if mode != "new" {
				oldMarker = readSyncFile(t, marker)
				oldBase = readSyncFile(t, base)
			}
			fault := errors.New("publication interrupted")
			s.seed = interruptPublication{f, at, fault}
			if _, err = s.Sync(ctx); !errors.Is(err, fault) {
				t.Fatalf("interruption missed: %v", err)
			}
			own := filepath.Join(dir, "devices", s.DeviceID()+".json")
			var sent folderManifest
			if err = json.Unmarshal(readSyncFile(t, own), &sent); err != nil || sent.Files[nativeNote].Hash != sum([]byte("note")) {
				t.Fatalf("device record missing: %v", err)
			}
			if _, err = os.Stat(filepath.Join(dir, proposal)); (mode == "after proposal" && err != nil) || (mode != "after proposal" && !os.IsNotExist(err)) {
				t.Fatalf("wrong proposal window: %v", err)
			}
			for path, old := range map[string][]byte{marker: oldMarker, base: oldBase} {
				if old == nil {
					if _, err = os.Stat(path); !os.IsNotExist(err) {
						t.Fatalf("created %s prematurely", path)
					}
				} else if !bytes.Equal(old, readSyncFile(t, path)) {
					t.Fatalf("changed %s prematurely", path)
				}
			}
			retry := &Service{Roots: s.Roots, Mapping: s.Mapping}
			if retry.DeviceID() != s.DeviceID() {
				t.Fatal("restart changed device")
			}
			if r, e := retry.Sync(ctx); e != nil || r.Partial {
				t.Fatalf("retry failed: %+v %v", r, e)
			}
			m, err := readMarker(ctx, f)
			if err != nil || m.Version != folderVersion || m.ID != testLineage {
				t.Fatalf("marker %+v: %v", m, err)
			}
			peer, peerRoot := folderFixture(t)
			configureTest(t, peer, dir)
			if r, e := peer.Sync(ctx); e != nil || r.Partial {
				t.Fatalf("peer failed: %+v %v", r, e)
			}
			assertFolderBytes(t, peerRoot, testContent+"note.md", "note")
			stable := map[string][]byte{marker: readSyncFile(t, marker), base: readSyncFile(t, base), own: readSyncFile(t, own)}
			if r, e := retry.Sync(ctx); e != nil || r.Partial || r.Downloaded+r.Uploaded+r.Deleted != 0 {
				t.Fatalf("not idempotent: %+v %v", r, e)
			}
			for path, prior := range stable {
				if !bytes.Equal(prior, readSyncFile(t, path)) {
					t.Fatalf("unstable %s", path)
				}
			}
		})
	}
}

// Both clients probed v4 before either published. The fixture DAV server
// ignores If-None-Match on PUT, including a retry of the elected proposal.
func TestWebDAVPreservesElectedProposal(t *testing.T) {
	peers, dir := platformExchange(t, "WebDAV")
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	old := folderMarker{ID: testLineage, Format: folderFormat, Version: 4}
	raw, err := json.Marshal(old)
	if err != nil {
		t.Fatal(err)
	}
	writeFolderTest(t, dir, "library.json", string(raw))
	publish := func(s *Service) {
		t.Helper()
		f, err := s.folderStorage(s.cfg)
		if err != nil {
			t.Fatal(err)
		}
		defer f.close()
		boot := folderManifest{Device: s.DeviceID(), Library: testLineage, Format: folderFormat, Version: folderVersion, Files: map[string]folderEntry{}}
		if err = s.publishBootstrap(ctx, f, old, noteMapping(), boot); err != nil {
			t.Fatal(err)
		}
	}
	publish(peers[0].Service)
	proposal := filepath.Join(dir, "devices", sum([]byte("bootstrap:" + testLineage))[:24]+".json")
	marker := filepath.Join(dir, "library.json")
	elected, actual := readSyncFile(t, proposal), readSyncFile(t, marker)
	publish(peers[1].Service)
	if !bytes.Equal(elected, readSyncFile(t, proposal)) || !bytes.Equal(actual, readSyncFile(t, marker)) {
		t.Fatal("late writer replaced the winner")
	}
}

func TestBootstrapConditionalPutWithoutMove(t *testing.T) {
	peers, dir := platformExchange(t, "WebDAV")
	s := peers[0].Service
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	// Model a server that supports conditional PUT but disallows MOVE.
	s.HC = &http.Client{Transport: webdavRoundTrip(func(req *http.Request) (*http.Response, error) {
		if req.Method == "MOVE" {
			return &http.Response{StatusCode: http.StatusMethodNotAllowed, Body: http.NoBody}, nil
		}
		if req.Method == http.MethodPut && req.Header.Get("If-None-Match") == "*" {
			if _, err := os.Stat(filepath.Join(dir, filepath.Base(req.URL.Path))); err == nil {
				req.Body.Close()
				return &http.Response{StatusCode: http.StatusPreconditionFailed, Body: http.NoBody}, nil
			}
		}
		return http.DefaultTransport.RoundTrip(req)
	})}
	f, err := s.folderStorage(s.cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer f.close()
	if err = f.create(ctx, "library.json", []byte("winner")); err != nil {
		t.Fatal(err)
	}
	if err = f.create(ctx, "library.json", []byte("late")); !os.IsExist(err) {
		t.Fatalf("late create: %v", err)
	}
	assertFolderBytes(t, dir, "library.json", "winner")
}

// tornMarker serves a partly written marker until its last read, like a DAV
// server answering while another peer's PUT has truncated the record.
type tornMarker struct {
	Transport
	reads, whole int
	marker       []byte
}

func (t *tornMarker) open(context.Context, string) (io.ReadCloser, error) {
	t.reads++
	if t.reads < t.whole {
		return io.NopCloser(bytes.NewReader(t.marker[:len(t.marker)/2])), nil
	}
	return io.NopCloser(bytes.NewReader(t.marker)), nil
}

func TestReadMarkerWaitsOutAnInPlaceRewrite(t *testing.T) {
	raw, _ := json.Marshal(folderMarker{Format: folderFormat, Version: 4, ID: testLineage})
	torn := &tornMarker{whole: 3, marker: raw}
	if m, err := readMarker(t.Context(), &folderStorage{torn}); err != nil || m.ID != testLineage || torn.reads != 3 {
		t.Fatal(m, err, torn.reads)
	}
	stuck := &tornMarker{whole: 100, marker: raw}
	if _, err := readMarker(t.Context(), &folderStorage{stuck}); err == nil || stuck.reads >= 100 {
		t.Fatal("a marker that stays unreadable was accepted", err, stuck.reads)
	}
}

// A sync reader observes the v5 writer between truncate and close. Stop
// the reader there so the test does not depend on filesystem timing.
type rewritingPeer struct {
	Transport
	first chan struct{}
}

func (p *rewritingPeer) open(ctx context.Context, name string) (io.ReadCloser, error) {
	if name == "library.json" && p.first != nil {
		close(p.first)
		p.first = nil
		return io.NopCloser(bytes.NewBufferString("{")), nil
	}
	return p.Transport.open(ctx, name)
}

func TestSyncRestartAfterCancellationDuringUpgradePublication(t *testing.T) {
	s, f, elected, mapping, _ := bootstrapFixture(t)
	s.Mapping = &mapping
	before, err := f.get(t.Context(), "library.json")
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	first := make(chan struct{})
	reader := &folderStorage{&rewritingPeer{f, first}}
	done := make(chan error, 1)
	go func() {
		_, err := readMarker(ctx, reader)
		done <- err
	}()
	<-first
	cancel()
	if err = <-done; !errors.Is(err, context.Canceled) {
		t.Fatal("cancelled sync accepted an incomplete upgrade", err)
	}
	restarted := &Service{Roots: s.Roots, Mapping: s.Mapping}
	retry := &folderStorage{&rewritingPeer{f, make(chan struct{})}}
	marker, err := readMarker(t.Context(), retry)
	if err != nil || marker != elected {
		t.Fatal("wrong election after restart", marker, err)
	}
	if _, _, err := restarted.bootstrapRecords(t.Context(), retry, marker); err != nil {
		t.Fatal(err)
	}
	after, err := f.get(t.Context(), "library.json")
	if err != nil || !bytes.Equal(before, after) {
		t.Fatal("reader replaced the published marker", err)
	}
}

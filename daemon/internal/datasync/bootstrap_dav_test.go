package datasync

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"strings"
	"sync/atomic"
	"testing"
)

// The fixture ignores If-None-Match on PUT. A second creator of the same
// immutable mapping must not truncate a record already visible to readers.
func TestWebDAVMappingCreatePreservesWinner(t *testing.T) {
	peers, dir := platformExchange(t, "WebDAV")
	data, err := json.Marshal(noteMapping())
	if err != nil {
		t.Fatal(err)
	}
	name := "objects/" + sum(data)
	for i, peer := range peers[:2] {
		f, err := peer.folderStorage(peer.cfg)
		if err != nil {
			t.Fatal(err)
		}
		err = f.create(t.Context(), name, data)
		f.close()
		if i == 0 && err != nil {
			t.Fatal(err)
		}
		if i == 1 && !os.IsExist(err) {
			t.Fatalf("late publisher overwrote committed mapping, got %v", err)
		}
	}
	assertFolderBytes(t, dir, name, string(data))
}

// A legacy peer can still publish the same mapping with an in-place PUT.
// Inject a short GET after the initial verification, at the elected proposal
// and at the final marker check. The next GET must verify the entire digest.
func TestWebDAVUpgradeWaitsForCommittedMapping(t *testing.T) {
	for _, shortAt := range []int32{2, 3} {
		t.Run(fmt.Sprintf("read-%d", shortAt), func(t *testing.T) {
			peers, dir := platformExchange(t, "WebDAV")
			s := peers[0].Service
			old := folderMarker{ID: testLineage, Format: folderFormat, Version: 4}
			raw, err := json.Marshal(old)
			if err != nil {
				t.Fatal(err)
			}
			writeFolderTest(t, dir, "library.json", string(raw))
			mapping := noteMapping()
			data, err := json.Marshal(mapping)
			if err != nil {
				t.Fatal(err)
			}
			name := "/objects/" + sum(data)
			var reads atomic.Int32
			s.HC = &http.Client{Transport: webdavRoundTrip(func(req *http.Request) (*http.Response, error) {
				if req.Method == http.MethodGet && strings.HasSuffix(req.URL.Path, name) && reads.Add(1) == shortAt {
					return &http.Response{StatusCode: http.StatusOK, Header: make(http.Header), Body: io.NopCloser(bytes.NewReader(data[:3])), Request: req}, nil
				}
				return http.DefaultTransport.RoundTrip(req)
			})}
			f, err := s.folderStorage(s.cfg)
			if err != nil {
				t.Fatal(err)
			}
			defer f.close()
			boot := folderManifest{Device: s.DeviceID(), Library: testLineage, Format: folderFormat, Version: folderVersion, Files: map[string]folderEntry{}}
			if err := s.publishBootstrap(t.Context(), f, old, mapping, boot); err != nil || reads.Load() != 4 {
				t.Fatalf("upgrade did not verify a complete replacement, reads=%d err=%v", reads.Load(), err)
			}
		})
	}
}

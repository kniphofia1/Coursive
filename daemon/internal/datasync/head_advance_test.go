package datasync

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
)

func TestPinnedHeadAdvanceDuringFetch(t *testing.T) {
	const key = "devices/a.json"
	old, fresh := cloudTag([]byte("earlier")), cloudTag([]byte("new"))
	for _, tc := range []struct {
		name   string
		cursor int64
		heads  map[string]string
		want   bool
	}{
		{"same peer", 10, map[string]string{key: fresh}, true},
		{"also another writer", 11, map[string]string{key: fresh, "devices/b.json": old}, false},
		{"library change", 10, map[string]string{"library.json": fresh}, false},
		{"changed again", 11, map[string]string{key: old}, false},
		{"nonadvancing cursor", 9, map[string]string{key: fresh}, false},
		{"bad body", 10, map[string]string{key: fresh}, false},
		{"unpinned", 10, map[string]string{key: fresh}, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var reads atomic.Int32
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				switch r.URL.Path {
				case "/" + key:
					w.Header().Set("ETag", fresh)
					if tc.name == "bad body" {
						io.WriteString(w, "wrong")
						return
					}
					io.WriteString(w, "new")
				case "/changes":
					if reads.Add(1) > 1 || r.URL.RawQuery != "after=9" {
						t.Error("unexpected reconciliation request", r.URL.RawQuery)
					}
					json.NewEncoder(w).Encode(cloudDelta{Version: 1, Cursor: tc.cursor, Heads: tc.heads})
				default:
					t.Error("unexpected request", r.URL.Path)
				}
			}))
			defer srv.Close()
			f := &CloudTransport{client: srv.Client(), endpoint: srv.URL + "/", pinCompression: tc.name != "unpinned", revisions: map[string]string{key: old}, round: &cloudRound{cursor: 9, heads: map[string][]byte{key: nil}}}
			r, err := f.fetchHead(t.Context(), key)
			if !tc.want {
				if !errors.Is(err, ErrChanged) || f.round.cursor != 9 || f.round.heads[key] != nil || f.revisions[key] != old {
					t.Fatal("accepted an inconsistent head", err)
				}
				if (tc.name == "bad body" || tc.name == "unpinned") && reads.Load() != 0 {
					t.Fatal("retried unverified content")
				}
				return
			}
			if err != nil {
				t.Fatal(err)
			}
			defer r.Close()
			b, err := io.ReadAll(r)
			if err != nil || string(b) != "new" || reads.Load() != 1 || f.round.cursor != 10 || string(f.round.heads[key]) != "new" || f.revisions[key] != fresh {
				t.Fatal("did not adopt the proven successor", err)
			}
		})
	}
}

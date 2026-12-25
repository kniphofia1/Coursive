package datasync

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvasfiles"
)

// Exercise the same WebDAV sync that users start from Settings with a pair
// of devices that both edited a card while the other was disconnected.
func TestWebDAVCanvasPartsKeepBothOfflineRevisions(t *testing.T) {
	server := davServer(t)
	a, b := newDevice(t), newDevice(t)
	connect(t, a, server.URL, false)
	connect(t, b, server.URL, false)
	const file = testBoard
	writeTestBoard(t, a.Roots.Library)
	const doc = `{"version":8,"layers":[],"objects":[{"id":"card","text":"base"}],"strokes":[{"id":"ink","points":[[1,3,0.6]]}]}`
	if err := os.MkdirAll(filepath.Join(a.Roots.Library, file), 0700); err != nil {
		t.Fatal(err)
	}
	open := func(d *device) *os.Root {
		t.Helper()
		r, e := os.OpenRoot(filepath.Join(d.Roots.Library, file))
		if e != nil {
			t.Fatal(e)
		}
		t.Cleanup(func() { r.Close() })
		return r
	}
	ra := open(a)
	base, e := canvasfiles.SaveCurrent(ra, "", []byte(doc))
	if e != nil {
		t.Fatal(e)
	}
	a.sync(t)
	b.sync(t)
	rb := open(b)
	heads := map[string]string{}
	for i, r := range []*os.Root{ra, rb} {
		body := strings.Replace(doc, "base", []string{"Mac edit", "Tablet edit"}[i], 1)
		v, e := canvasfiles.SaveCurrent(r, base.Token, []byte(body))
		if e != nil {
			t.Fatal(e)
		}
		heads[v.Heads[0]] = string(v.Document)
	}
	a.sync(t)
	b.sync(t)
	a.sync(t)
	for _, r := range []*os.Root{ra, rb} {
		v, e := canvasfiles.Current(r)
		if e != nil || v.Incomplete || len(v.Heads) != 2 {
			t.Fatal(v.Heads, e)
		}
		for _, id := range v.Heads {
			v, e := canvasfiles.Export(r, id)
			if e != nil || string(v.Document) != heads[id] {
				t.Fatal(id, e)
			}
		}
	}
}

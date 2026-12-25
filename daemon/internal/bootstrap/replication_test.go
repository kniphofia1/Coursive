package bootstrap

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/datasync"
	"github.com/walkerkiller/coursive/daemon/internal/testfixture/v4"
	"github.com/walkerkiller/coursive/daemon/internal/upgrade"
)

const lineage = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

func putRecord(t *testing.T, root, name string, v any) {
	t.Helper()
	b, err := json.Marshal(v)
	if err != nil {
		t.Fatal(err)
	}
	putBytes(t, root, name, b)
}
func putBytes(t *testing.T, root, name string, b []byte) {
	t.Helper()
	p := filepath.Join(root, name)
	if e := os.MkdirAll(filepath.Dir(p), 0700); e != nil {
		t.Fatal(e)
	}
	if e := os.WriteFile(p, b, 0600); e != nil {
		t.Fatal(e)
	}
}
func TestUpgradeRemoteV5LocalV4(t *testing.T) {
	ctx := t.Context()
	remote := t.TempDir()
	putRecord(t, remote, "library.json", map[string]any{"format": "coursive-folder", "version": 4, "id": lineage})
	type replica struct {
		src, data string
		sync      *datasync.Service
	}
	device := func(id string) replica {
		source := v4.Build(t)
		data := t.TempDir()
		putRecord(t, data, "sync.json", map[string]any{"kind": "folder", "local_folder": remote, "auto": true, "full_library_confirmed": true, "device_id": id, "video": true})
		original := []byte("before")
		files := map[string]any{}
		for _, name := range []string{"notes/from-a.md", "notes/from-b.md"} {
			files["library/"+name] = map[string]any{"sha256": fmt.Sprintf("%x", sha256.Sum256(original)), "size": len(original), "clock": map[string]int{"old": 1}}
			putBytes(t, source, name, original)
		}
		putRecord(t, data, "library-base-"+lineage+".json", map[string]any{"library": lineage, "files": files})
		return replica{source, data, &datasync.Service{Roots: datasync.Roots{Library: source, Data: data}}}
	}
	a, b := device("112233445566"), device("abcdef012345")
	putBytes(t, a.src, "notes/from-a.md", []byte("remote edit"))
	putBytes(t, b.src, "notes/from-b.md", []byte("offline edit"))
	stage := func(r replica) upgrade.Ledger {
		l, e := upgrade.Stage(ctx, r.src, r.src, lineage, nil)
		if e != nil {
			t.Fatal(e)
		}
		return l
	}
	la := stage(a)
	if _, e := upgrade.Activate(ctx, a.src, a.src, nil); e != nil {
		t.Fatal(e)
	}
	a.sync.Mapping = replicationMap(la)
	if _, e := a.sync.Sync(ctx); e != nil {
		t.Fatal(e)
	}
	peer, e := b.sync.ProbeUpgrade(ctx, lineage)
	if e != nil || peer == nil || !peer.Native() {
		t.Fatal("probe", e)
	}
	lb := stage(b)
	mapping := replicationMap(lb)
	receipt, e := upgrade.ActivateJoined(ctx, b.src, nil, func(ctx context.Context, root string, l upgrade.Ledger) error { return peer.Join(ctx, root, mapping) })
	if e != nil {
		t.Fatal(e)
	}
	if len(receipt.Joined) == 0 {
		t.Fatal("missing joined audit")
	}
	own := filepath.Join(remote, "devices", "abcdef012345.json")
	if _, e = os.Stat(own); !os.IsNotExist(e) {
		t.Fatal("early publication")
	}
	check := func(root, name, want string) {
		t.Helper()
		dest := strings.TrimPrefix(mapping.Paths["library/notes/"+name+".md"].Target, "library/")
		data, e := os.ReadFile(filepath.Join(root, dest))
		if e != nil || string(data) != want {
			t.Fatalf("%s got %q, %v", dest, data, e)
		}
	}
	check(b.src, "from-a", "remote edit")
	check(b.src, "from-b", "offline edit")
	b.sync.Mapping = mapping
	if ok, e := b.sync.AdoptJoinedBase(); !ok || e != nil {
		t.Fatal(ok, e)
	}
	if res, e := b.sync.Sync(ctx); e != nil || res.Deleted != 0 {
		t.Fatal(res, e)
	}
	if _, e = os.Stat(own); e != nil {
		t.Fatal(e)
	}
	if res, e := a.sync.Sync(ctx); e != nil || res.Deleted != 0 {
		t.Fatal(res, e)
	}
	check(a.src, "from-a", "remote edit")
	check(a.src, "from-b", "offline edit")
}

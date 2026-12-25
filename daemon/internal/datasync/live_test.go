package datasync

import (
	"bytes"
	"context"
	"github.com/walkerkiller/coursive/daemon/internal/cloudsync"
	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestPinnedJoinAndOfflineArchive(t *testing.T) {
	root, e := os.OpenRoot(t.TempDir())
	if e != nil {
		t.Fatal(e)
	}
	defer root.Close()
	tls, pin, e := cloudsync.Identity(root)
	if e != nil {
		t.Fatal(e)
	}
	_, same, e := cloudsync.Identity(root)
	if e != nil || pin != same {
		t.Fatal("identity changed")
	}
	token := strings.Repeat("a", 40)
	h := httptest.NewUnstartedServer(&cloudsync.Handler{Root: root, Token: token})
	h.TLS = tls
	h.StartTLS()
	defer h.Close()
	settings := Settings{Kind: "cloud", URL: h.URL, TLSPin: strings.Repeat("0", 64), User: "owner", Pass: &token, Folder: "Study", Auto: true, Switch: true}
	d := newDevice(t)
	if _, e := d.Configure(t.Context(), settings); e == nil {
		t.Fatal("accepted wrong pin")
	}
	settings.TLSPin = pin
	writeTestBoard(t, d.Roots.Library)
	awaitSwitch(t, d.Service, settings)
	d.sync(t)
	d.folderIO = &folderIO{}
	d.sync(t)
	if d.folderIO.localBytes != 0 || d.folderIO.copies != 0 {
		t.Fatalf("warm read: %+v", d.folderIO)
	}
	var archive bytes.Buffer
	if e = d.Export(t.Context(), &archive, false); e != nil {
		t.Fatal(e)
	}
	for _, mode := range []string{"blank", "confirmed", "zip"} {
		t.Run(mode, func(t *testing.T) {
			b := newDevice(t)
			b.Roots.Library = t.TempDir()
			local, e := os.OpenRoot(b.Roots.Library)
			if e != nil {
				t.Fatal(e)
			}
			c, e := spaces.Initialize(local)
			if e != nil {
				t.Fatal(e)
			}
			original := c.Snapshot().Format.LibraryID
			local.Close()
			var staged Candidate
			b.Adopt = func(candidate Candidate) error { staged = candidate; return nil }
			if mode == "zip" {
				preview, e := b.Receive(t.Context(), bytes.NewReader(archive.Bytes()))
				if e != nil || !preview.Foreign {
					t.Fatal(preview, e)
				}
				if _, e = b.Restore(t.Context(), preview.ID, "adopt"); e != nil {
					t.Fatal(e)
				}
			} else {
				in := settings
				if mode == "confirmed" {
					writeFolderTest(t, b.Roots.Library, c.Snapshot().Personal().Dir()+"/materials/notes/keep.md", "local")
					if _, e := b.Configure(t.Context(), in); e != ErrConfirmJoin {
						t.Fatalf("confirm %v", e)
					}
					in.Adopt = true
				}
				if _, e = b.Configure(t.Context(), in); e != nil {
					t.Fatal(e)
				}
			}
			if staged.Root == "" {
				t.Fatal("no generation")
			}
			defer os.RemoveAll(staged.Root)
			if id, _ := b.Roots.archiveLibraryID(); id != original {
				t.Fatal("source replaced before drain")
			}
			if _, e = os.Stat(filepath.Join(staged.Root, testBoard, "canvas.json")); e != nil {
				t.Fatal(e)
			}
			if e = staged.Connect(); e != nil {
				t.Fatal(e)
			}
			if mode != "zip" {
				next := &Service{Roots: Roots{Library: staged.Root, Data: b.Roots.Data}, Seal: b.Seal, Unseal: b.Unseal}
				if _, e := next.Sync(t.Context()); e != nil {
					t.Fatal(e)
				}
			}
		})
	}
}

func TestBurstRescansWholeDirtyCanvasAndExpires(t *testing.T) {
	d := newDevice(t)
	writeTestBoard(t, d.Roots.Library)
	c := &folderCache{}
	before, err := d.scanWorking(t.Context(), c)
	if err != nil || len(before) == 0 {
		t.Fatal(err)
	}
	ctx := context.WithValue(t.Context(), scanHint{}, testBoard)
	prior := d.burst.at
	name := filepath.Join(d.Roots.Library, testBoard, "canvas.json")
	if err := os.Remove(name); err != nil {
		t.Fatal(err)
	}
	after, err := d.scanWorking(ctx, c)
	if err != nil || len(after) != len(before)-1 || !prior.Equal(d.burst.at) {
		t.Fatal(len(after), err)
	}
	d.burst.at = time.Now().Add(-time.Minute)
	if _, err = d.scanWorking(ctx, c); err != nil || d.burst.at.Before(prior) {
		t.Fatal(err)
	}
}

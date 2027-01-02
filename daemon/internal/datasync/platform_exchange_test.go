package datasync

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvasfiles"
	"golang.org/x/net/webdav"
	"golang.org/x/text/unicode/norm"
)

// The Android replica uses HTTP, not a host directory path. Mirror the wire
// protocol and persistent grant using a private provider root for each test.
func tabletBridge(t *testing.T, dir string) string {
	t.Helper()
	root, err := os.OpenRoot(dir)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { root.Close() })
	transport := &LocalFolder{root}
	handler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer fixture" {
			http.Error(w, "stale bridge", http.StatusUnauthorized)
			return
		}
		p := r.URL.Query().Get("path")
		if r.URL.Path == "/list" && p == "objects" {
			var names []string
			entries, err := os.ReadDir(filepath.Join(dir, "objects"))
			if err != nil && !os.IsNotExist(err) {
				http.Error(w, err.Error(), 500)
				return
			}
			for _, entry := range entries {
				if digestOK(entry.Name()) {
					names = append(names, entry.Name())
				}
			}
			json.NewEncoder(w).Encode(names)
			return
		}
		if r.URL.Path == "/list" && p == "root" {
			names, err := transport.rootNames(r.Context())
			if err != nil {
				http.Error(w, err.Error(), 500)
				return
			}
			json.NewEncoder(w).Encode(names)
			return
		}
		if r.URL.Path == "/list" && p == "devices" {
			names, err := transport.devices(r.Context())
			if err != nil {
				http.Error(w, err.Error(), 500)
				return
			}
			json.NewEncoder(w).Encode(names)
			return
		}
		if r.URL.Path != "/file" {
			http.NotFound(w, r)
			return
		}
		if r.Method == "PUT" {
			if r.ContentLength < 0 {
				http.Error(w, "length", 400)
				return
			}
			var err error
			if r.Header.Get("If-None-Match") == "*" {
				var data []byte
				data, err = io.ReadAll(r.Body)
				if err == nil {
					err = transport.create(r.Context(), p, data)
				}
			} else {
				err = transport.put(r.Context(), p, r.Body)
			}
			if os.IsExist(err) {
				w.WriteHeader(412)
			} else if err != nil {
				http.Error(w, err.Error(), 500)
			}
			return
		}
		f, err := transport.open(r.Context(), p)
		if err != nil {
			http.NotFound(w, r)
			return
		}
		defer f.Close()
		io.Copy(w, f)
	})
	srv := httptest.NewServer(handler)
	t.Cleanup(srv.Close)
	return srv.URL
}

func platformExchange(t *testing.T, mode string) ([3]*device, string) {
	t.Helper()
	dir := t.TempDir()
	settings := Settings{Kind: "folder", LocalFolder: dir, Video: new(false)}
	if mode == "WebDAV" {
		srv := httptest.NewServer(&webdav.Handler{FileSystem: webdav.Dir(dir), LockSystem: webdav.NewMemLS()})
		t.Cleanup(srv.Close)
		settings = Settings{Kind: "webdav", URL: srv.URL, Folder: "Exchange", Video: new(false)}
		dir = filepath.Join(dir, "Exchange")
	}
	peers := [3]*device{newDevice(t), newDevice(t), newDevice(t)}
	for i, d := range peers {
		if i == 2 && mode == "folder" {
			settings.LocalFolder = "content://fixture/tree/library"
			settings.BridgeURL = tabletBridge(t, dir)
			settings.BridgeToken = "fixture"
		}
		if _, err := d.Configure(t.Context(), settings); err != nil {
			t.Fatal(err)
		}
	}
	return peers, dir
}
func settlePeers(t *testing.T, nodes [3]*device, order []int) {
	t.Helper()
	for range 2 {
		for _, i := range order {
			nodes[i].sync(t)
		}
	}
}

func TestThreePlatformLibraryExchange(t *testing.T) {
	for _, mode := range []string{"folder", "WebDAV"} {
		for _, order := range [][]int{{0, 1, 2}, {0, 2, 1}, {1, 0, 2}, {1, 2, 0}, {2, 0, 1}, {2, 1, 0}} {
			t.Run(fmt.Sprint(mode, order), func(t *testing.T) {
				nodes, dir := platformExchange(t, mode)
				win, mac, tablet := nodes[0], nodes[1], nodes[2]
				const note = "library/" + testContent + "notes/offline.md"
				const log = "data/agent/usage.jsonl"
				const video = "library/" + testContent + "courses/new/lecture.mp4"
				win.write(t, note, "base", 24*time.Hour)
				win.write(t, log, "{\"id\":\"base\"}\n", time.Hour)
				win.write(t, video, "private video", 0)
				mac.write(t, "library/"+testContent+"notes/"+norm.NFD.String("Café")+"/page.md", "from Mac", 0)
				writeFolderTest(t, mac.Roots.Library, testContent+"notes/.DS_Store", "metadata")
				writeFolderTest(t, mac.Roots.Library, testContent+"notes/._page.md", "fork")
				tablet.write(t, "data/agent/bot/memory/preferences.md", "from tablet", 0)
				win.write(t, "library/"+testContent+"courses/new/course.json", `{"id":"new"}`, 0)
				const book = testBoard
				writeTestBoard(t, win.Roots.Library)
				const seed = `{"version":8,"layers":[],"objects":[{"id":"card","text":"base"}],"strokes":[]}`
				openBook := func(d *device) *os.Root {
					path := filepath.Join(d.Roots.Library, book)
					if err := os.MkdirAll(path, 0700); err != nil {
						t.Fatal(err)
					}
					root, err := os.OpenRoot(path)
					if err != nil {
						t.Fatal(err)
					}
					t.Cleanup(func() { root.Close() })
					return root
				}
				save := func(root *os.Root, token, body string) string {
					v, err := canvasfiles.SaveCurrent(root, token, []byte(body))
					if err != nil {
						t.Fatal(err)
					}
					return v.Token
				}
				initial := save(openBook(win), "", seed)
				settlePeers(t, nodes, order)
				// Different heights and independent ink. The newer concurrent
				// card edit is on the shorter branch.
				left, right := openBook(mac), openBook(tablet)
				tall := strings.Replace(seed, "base", "older", 1)
				head := save(left, initial, tall)
				tall = strings.Replace(tall, `"strokes":[]`, `"strokes":[{"id":"pen-m","points":[[1,2]]}]`, 1)
				save(left, head, tall)
				time.Sleep(2 * time.Millisecond)
				short := strings.NewReplacer("base", "latest", `"strokes":[]`, `"strokes":[{"id":"pen-t","points":[[3,4]]}]`).Replace(seed)
				save(right, initial, short)
				win.write(t, "library/"+testContent+"notes/Café/new.md", "second", 0)
				for i, d := range nodes {
					d.write(t, note, fmt.Sprintf("offline-%d", i), time.Duration(3-i)*time.Hour)
					d.write(t, log, fmt.Sprintf("{\"id\":\"base\"}\n{\"id\":\"node-%d\"}\n", i), time.Hour)
				}
				settlePeers(t, nodes, order)
				var bytes string
				for i, d := range nodes {
					if d.read(note) != "offline-2" || d.read(log) != "{\"id\":\"base\"}\n{\"id\":\"node-0\"}\n{\"id\":\"node-1\"}\n{\"id\":\"node-2\"}\n" {
						t.Fatal("out-of-order merge", d.read(note), d.read(log))
					}
					if d.read("data/agent/bot/memory/preferences.md") != "from tablet" || d.read("library/"+testContent+"courses/new/course.json") != `{"id":"new"}` {
						t.Fatal("scope")
					}
					v, err := canvasfiles.Current(openBook(d))
					if err != nil || v.Incomplete {
						t.Fatal(err)
					}
					if i > 0 && bytes != string(v.Document) {
						t.Fatal("different canvas bytes")
					}
					bytes = string(v.Document)
					for _, want := range []string{"latest", "pen-m", "pen-t"} {
						if !strings.Contains(bytes, want) {
							t.Fatalf("missing %s in %s", want, bytes)
						}
					}
					if i != 0 && d.read(video) != "<missing>" {
						t.Fatal("opt-out transferred video")
					}
					if _, err := os.Stat(filepath.Join(d.Roots.Library, ConflictDir)); !os.IsNotExist(err) {
						t.Fatal("conflict copy", err)
					}
				}
				manifest, err := os.ReadFile(filepath.Join(dir, "devices", mac.cfg.DeviceID+".json"))
				if err != nil {
					t.Fatal(err)
				}
				if strings.Contains(string(manifest), ".DS_Store") || strings.Contains(string(manifest), "._page") || !strings.Contains(string(manifest), "Café/page.md") {
					t.Fatal("nonportable paths in manifest")
				}
				if win.read("library/"+testContent+"notes/Café/page.md") != "from Mac" {
					t.Fatal("NFD path did not arrive")
				}
				// A causally later writer with an older wall clock wins.
				win.write(t, note, "causal edit", 72*time.Hour)
				win.sync(t)
				h := sha256.Sum256([]byte("causal edit"))
				object := filepath.Join(dir, "objects", hex.EncodeToString(h[:]))
				if err := os.WriteFile(object, []byte("partial"), 0600); err != nil {
					t.Fatal(err)
				}
				if _, err := tablet.Sync(t.Context()); err == nil || tablet.read(note) != "offline-2" {
					t.Fatal("installed incomplete object", err)
				}
				if err := os.WriteFile(object, []byte("causal edit"), 0600); err != nil {
					t.Fatal(err)
				}
				if res := tablet.sync(t); res.Downloaded == 0 {
					t.Fatal("missing hot refresh count")
				}
				settlePeers(t, nodes, order)
				for _, d := range nodes {
					if d.read(note) != "causal edit" {
						t.Fatal("clock skew")
					}
				}
			})
		}
	}
}

func TestPortableLibraryNames(t *testing.T) {
	for _, name := range []string{"CON", "NUL.txt", "Aux", "PRN.md", "com1", "LPT9.doc", "LPT².doc", "NUL .txt", "COM1 .txt", "COM³.txt", "data\u0085.pdf", "a:stream", "a<b", "a>b", "a\"b", "a|b", "a?b", "a*b", "end ", "dot."} {
		if portablePath("library/" + testContent + "notes/" + name) {
			t.Fatal(name)
		}
	}
	if validatePortableNames(map[string]bool{"library/ABC/a": true, "library/abc/b": true}) == nil {
		t.Fatal("case aliases")
	}
	a := newDevice(t)
	connect(t, a, davServer(t).URL, false)
	a.write(t, "library/"+testContent+"notes/item.md", "old", time.Hour)
	a.sync(t)
	p, _ := a.Roots.Abs("library/" + testContent + "notes/item.md")
	if err := os.Chmod(p, 0400); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.Chmod(p, 0600) })
	if err := writeFile(a.Roots.Library, p, time.Time{}, func(f *os.File) error { _, err := f.WriteString("new"); return err }); err != nil {
		t.Fatal(err)
	}
	if a.read("library/"+testContent+"notes/item.md") != "new" {
		t.Fatal("read-only replacement")
	}
}

func TestObsoleteManifestCannotAdvertiseAUsableLibrary(t *testing.T) {
	for _, mode := range []string{"folder", "WebDAV"} {
		t.Run(mode, func(t *testing.T) {
			peers, dir := platformExchange(t, mode)

			if _, err := os.Stat(filepath.Join(dir, "library.json")); !os.IsNotExist(err) {
				t.Fatal("configure committed a marker")
			}
			writeFolderTest(t, dir, "library.json", `{"format":"coursive-folder","version":2,"id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}`)
			if _, err := peers[0].Sync(t.Context()); err == nil {
				t.Fatal("implicit legacy transfer")
			}
		})
	}
}

func TestThreePlatformStaleBridgeToken(t *testing.T) {
	dir := t.TempDir()
	f := AndroidSAF{tabletBridge(t, dir), "stale", http.DefaultClient}
	if _, err := f.objects(t.Context()); !errors.Is(err, errBridge) {
		t.Fatalf("stale listing: %v", err)
	}
	if _, err := f.open(t.Context(), "library.json"); !errors.Is(err, errBridge) {
		t.Fatalf("stale read: %v", err)
	}
	f.token = "fixture"
	if _, err := f.objects(t.Context()); err != nil {
		t.Fatalf("renewed bridge: %v", err)
	}
}

func TestAndroidSAFMarksUploadProbes(t *testing.T) {
	probes := map[string]string{}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == "PUT" {
			io.Copy(io.Discard, r.Body)
			return
		}
		probes[r.URL.Query().Get("path")] = r.URL.Query().Get("probe")
		http.NotFound(w, r)
	}))
	defer srv.Close()
	d := newDevice(t)
	body := "object body"
	writeFolderTest(t, d.Roots.Data, "note.md", body)
	abs := filepath.Join(d.Roots.Data, "note.md")
	f := &folderStorage{&AndroidSAF{srv.URL, "fixture", srv.Client()}}
	h := fmt.Sprintf("%x", sha256.Sum256([]byte(body)))
	if uploaded, err := d.ensureObject(t.Context(), f, File{Abs: abs, Size: int64(len(body))}, h, nil); err != nil || !uploaded {
		t.Fatal(uploaded, err)
	}
	if _, err := f.open(t.Context(), "objects/other"); !os.IsNotExist(err) {
		t.Fatal(err)
	}
	if probes["objects/"+h] != "1" || probes["objects/other"] != "" {
		t.Fatalf("probes %v", probes)
	}
}

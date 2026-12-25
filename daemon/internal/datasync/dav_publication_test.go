package datasync

import (
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
)

func TestThreePlatformDAVBackupOnly(t *testing.T) {
	srv := davServer(t)
	d := newDevice(t)
	var archive, manifest atomic.Bool
	d.HC = &http.Client{Transport: webdavRoundTrip(func(r *http.Request) (*http.Response, error) {
		if r.Method == "MOVE" {
			return &http.Response{StatusCode: 405, Body: http.NoBody}, nil
		}
		if r.Method == "PUT" {
			if strings.Contains(r.URL.Path, "/backups/") && strings.HasSuffix(r.URL.Path, ".zip") {
				archive.Store(true)
			}
			if strings.Contains(r.URL.Path, "/devices/") || strings.HasSuffix(r.URL.Path, "/library.json") {
				manifest.Store(true)
			}
		}
		return http.DefaultTransport.RoundTrip(r)
	})}
	connect(t, d, srv.URL, false)
	if !d.Status().BackupOnly {
		t.Fatal("unsafe server offered as bidirectional")
	}
	d.write(t, "library/"+testContent+"notes/offline.md", "local", 0)
	if r := d.sync(t); r.Uploaded != 1 || !archive.Load() || manifest.Load() || r.Downloaded+r.Deleted != 0 {
		t.Fatal(r)
	}
}

func TestPortableLibraryLostMarkerStopsDeletions(t *testing.T) {
	remote := t.TempDir()
	d := newDevice(t)
	configureTest(t, d.Service, remote)
	d.sync(t)
	own := filepath.Join(remote, "devices", d.DeviceID()+".json")
	before := readSyncFile(t, own)
	if err := os.Remove(filepath.Join(remote, "library.json")); err != nil {
		t.Fatal(err)
	}
	if _, err := d.Sync(t.Context()); !errors.Is(err, errMissingMarker) {
		t.Fatal(err)
	}
	if string(before) != string(readSyncFile(t, own)) {
		t.Fatal("advanced after marker loss")
	}
}

func TestSAFClosedLoopbackDoesNotLeakNetworkError(t *testing.T) {
	srv := davServer(t)
	srv.Close()
	saf := AndroidSAF{srv.URL, "valid", srv.Client()}
	_, err := saf.open(t.Context(), "library.json")
	if !errors.Is(err, errBridge) || strings.Contains(err.Error(), "127.0.0.1") {
		t.Fatal(err)
	}
}

func TestPortableLibraryChangeTime(t *testing.T) {
	path := filepath.Join(t.TempDir(), "record")
	if err := os.WriteFile(path, []byte("base"), 0600); err != nil {
		t.Fatal(err)
	}
	read := func() int64 {
		st, err := os.Lstat(path)
		if err != nil {
			t.Fatal(err)
		}
		at, err := changeTime(path, st)
		if err != nil {
			t.Fatal(err)
		}
		return at
	}
	st, err := os.Lstat(path)
	if err != nil {
		t.Fatal(err)
	}
	changed, closeWatch, err := watchWrites([]installation{{dest: path, old: st}})
	if err != nil {
		t.Fatal(err)
	}
	defer closeWatch()
	first := read()
	for range 32 {
		if read() != first {
			t.Fatal("metadata read changed the timestamp")
		}
	}
	if changed() {
		t.Fatal("metadata read reported as a write")
	}
	rewriteSameRevision(t, path, "edit")
	if read() == first && !changed() {
		t.Fatal("same-mtime edit not detected")
	}
}

package datasync

import (
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"testing"
)

func TestFolderObjectReceiptsAndRepair(t *testing.T) {
	for _, restart := range []bool{false, true} {
		for _, damage := range []string{"missing", "truncated", "same size", "restored mtime"} {
			name := "warm/"
			if restart {
				name = "restart/"
			}
			t.Run(name+damage, func(t *testing.T) {
				s, root := folderFixture(t)
				exchange := t.TempDir()
				leases := 0
				acquire := func(grant string) (string, func(), error) {
					if grant != "bookmark:folder" {
						t.Fatal(grant)
					}
					leases++
					return exchange, func() { leases-- }, nil
				}
				s.AcquireFolder = acquire
				if _, err := s.Configure(t.Context(), Settings{Kind: "folder", LocalFolder: "bookmark:folder", Auto: true}); err != nil {
					t.Fatal(err)
				}
				writeFolderTest(t, root, testContent+"file.md", "two")
				runFolderTest(t, s)
				if !s.folderUnchanged(t.Context()) {
					t.Fatal("missing baseline")
				}
				p := filepath.Join(exchange, "objects", sum([]byte("two")))
				var err error
				switch damage {
				case "missing":
					err = os.Remove(p)
				case "truncated":
					err = os.Truncate(p, 1)
				case "same size":
					err = os.WriteFile(p, []byte("bad"), 0600)
				case "restored mtime":
					rewriteSameRevision(t, p, "bad")
				}
				if err != nil {
					t.Fatal(err)
				}
				if restart {
					s = &Service{Roots: s.Roots, AcquireFolder: acquire}
				}
				s.folderIO = &folderIO{}
				if s.runAutomaticSync(t.Context(), nil) {
					t.Fatal("failed automatic repair")
				}
				if r := s.Status().Last; r.Uploaded != 1 || r.Partial || r.Bytes != 3 || string(readSyncFile(t, p)) != "two" || !s.folderUnchanged(t.Context()) || leases != 0 {
					t.Fatalf("repair: %+v leases=%d", r, leases)
				}
				if s.folderIO.localBytes != 3 || s.folderIO.copies != 0 {
					t.Fatalf("unexpected source work: %+v", s.folderIO)
				}
				*s.folderIO = folderIO{}
				if r := runFolderTest(t, s); r.Uploaded != 0 || *s.folderIO != (folderIO{}) {
					t.Fatalf("repaired receipt not reusable: %+v %+v", r, s.folderIO)
				}
			})
		}
	}
}

func TestPrivateFolderCacheIsDisposable(t *testing.T) {
	s, _ := autoFolder(t)
	writeFolderTest(t, s.Roots.Library, testContent+"hello.md", "hello")
	runFolderTest(t, s)
	p := filepath.Join(s.Roots.Data, s.idle.scope.cacheName())
	fi, err := os.Lstat(p)
	if err != nil || !fi.Mode().IsRegular() || runtime.GOOS != "windows" && fi.Mode().Perm() != 0600 {
		t.Fatalf("cache %v %v", fi, err)
	}
	if files, err := s.Roots.ScanData(); err != nil || len(files) != 0 {
		t.Fatalf("private files exported: %v %v", files, err)
	}
	for _, corrupt := range []string{"checksum", "truncated", "scope"} {
		switch corrupt {
		case "checksum":
			raw := readSyncFile(t, p)
			raw[0] ^= 1
			err = os.WriteFile(p, raw, 0600)
		case "truncated":
			err = os.Truncate(p, 7)
		case "scope":
			different := s.idle.scope
			different.Exchange.Inode++
			c := s.idle.scope.load(s.Roots.Data)
			c.Scope = different
			c.save(s.Roots.Data)
		}
		if err != nil {
			t.Fatal(err)
		}
		s = &Service{Roots: s.Roots, folderIO: &folderIO{}}
		if r := runFolderTest(t, s); r.Uploaded != 0 || r.Partial || s.folderIO.copies != 2 || s.folderIO.localBytes <= 5 || s.folderIO.objectBytes <= 5 {
			t.Fatalf("%s fallback: %+v, %+v", corrupt, r, s.folderIO)
		}
		*s.folderIO = folderIO{}
		if r := runFolderTest(t, s); r.Partial || *s.folderIO != (folderIO{}) {
			t.Fatal("cache not rebuilt")
		}
	}
}

func TestFolderCachedSourceChangedDuringRound(t *testing.T) {
	s, exchange := autoFolder(t)
	p := filepath.Join(s.Roots.Library, testContent, "note.md")
	writeFolderTest(t, s.Roots.Library, testContent+"note.md", "one")
	runFolderTest(t, s)
	object := filepath.Join(exchange, "objects", sum([]byte("one")))
	if err := os.Remove(object); err != nil {
		t.Fatal(err)
	}
	edited := false
	s.Publish = func(kind string, value any) {
		if kind == "sync_progress" && !edited && s.Status().Progress.Step == "校验并上传文件" {
			edited = true
			rewriteSameRevision(t, p, "two")
		}
	}
	if _, err := s.Sync(t.Context()); !edited || !errors.Is(err, errObjectMismatch) {
		t.Fatalf("stale source: edited=%v err=%v", edited, err)
	}
	if _, err := os.Stat(object); !os.IsNotExist(err) {
		t.Fatal("published under old digest")
	}
	if r := runFolderTest(t, s); r.Uploaded != 1 || string(readSyncFile(t, filepath.Join(exchange, "objects", sum([]byte("two"))))) != "two" {
		t.Fatal(r)
	}
}

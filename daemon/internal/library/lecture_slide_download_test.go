package library

import (
	"bytes"
	"errors"
	"os"
	"path/filepath"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/courses"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func TestSlideDownloadSettlesFilesAndIndexesTogether(t *testing.T) {
	for _, installed := range []bool{false, true} {
		name := "first download"
		if installed {
			name = "existing directory"
		}
		t.Run(name, func(t *testing.T) {
			l, _ := reviewFixture(t)
			ctx := t.Context()
			lec, err := l.Store.Lecture(ctx, "one")
			if err != nil {
				t.Fatal(err)
			}
			dir := lec.Dir + "/" + courses.SlideDirectory
			first := courses.SlideDownload{Name: "0001.jpg", TSec: 17, RemoteURL: "https://example.test/first"}
			second := courses.SlideDownload{Name: "0002.png", TSec: 23, IsKey: true, RemoteURL: "https://example.test/second"}
			fallback := courses.SlideDownload{Name: "0003.webp", TSec: 29, RemoteURL: "https://example.test/fallback"}
			const oldFrame = "existing image"
			const newFrame = "new image"
			if installed {
				if err := l.DownloadSlides(ctx, lec.ID, []courses.SlideDownload{first}, func(targets []courses.SlideDownloadTarget) error {
					return os.WriteFile(targets[0].Destination, []byte(oldFrame), 0600)
				}); err != nil {
					t.Fatal(err)
				}
				if err := os.WriteFile(l.Abs(dir+"/older-canvas-source.jpg"), []byte("saved reference"), 0600); err != nil {
					t.Fatal(err)
				}
			} else {
				remote := []store.Slide{
					{Idx: 1, TSec: first.TSec, RemoteURL: first.RemoteURL},
					{Idx: 2, TSec: second.TSec, RemoteURL: second.RemoteURL},
				}
				if err := l.Store.SeedRemoteSlides(ctx, lec.ID, remote); err != nil {
					t.Fatal(err)
				}
				rows, err := l.Store.Slides(ctx, lec.ID)
				if err != nil || len(rows) != 2 || rows[1] != remote[1] {
					t.Fatalf("initial remote listing = %+v, %v", rows, err)
				}
			}
			manifest := lec.Dir + "/lecture.json"
			check := func(rel string, want []byte) {
				t.Helper()
				got, err := os.ReadFile(l.Abs(rel))
				if want == nil {
					if !os.IsNotExist(err) {
						t.Fatalf("%s exists after failed or partial publication: %q, %v", rel, got, err)
					}
				} else if err != nil || !bytes.Equal(got, want) {
					t.Fatalf("%s = %q, %v", rel, got, err)
				}
			}
			oldManifest, err := os.ReadFile(l.Abs(manifest))
			if err != nil {
				t.Fatal(err)
			}
			indexPath := dir + "/" + courses.SlideIndexName
			oldIndex, err := os.ReadFile(l.Abs(indexPath))
			if err != nil && !os.IsNotExist(err) {
				t.Fatal(err)
			}
			if err := l.DownloadSlides(ctx, lec.ID, []courses.SlideDownload{fallback}, func([]courses.SlideDownloadTarget) error { return nil }); err == nil {
				t.Fatal("download with no usable images was reported as successful")
			}
			check(manifest, oldManifest)
			check(indexPath, oldIndex)
			download := func() error {
				return l.DownloadSlides(ctx, lec.ID, []courses.SlideDownload{first, second, fallback}, func(targets []courses.SlideDownloadTarget) error {
					if installed {
						if targets[0].CachedBytes != int64(len(oldFrame)) {
							t.Fatal("installed frame was not offered for reuse")
						}
					} else if err := os.WriteFile(targets[0].Destination, []byte(oldFrame), 0600); err != nil {
						return err
					}
					if err := os.WriteFile(targets[1].Destination, []byte(newFrame), 0600); err != nil {
						return err
					}
					return os.WriteFile(targets[2].Destination+".part", []byte("short transfer"), 0600)
				})
			}
			allow := rejectMirrorCommit(t, l.Store.DB, "INSERT ON slides")
			requireMirrorCommitFailure(t, download())
			check(manifest, oldManifest)
			check(indexPath, oldIndex)
			check(dir+"/"+second.Name, nil)
			if installed {
				check(dir+"/"+first.Name, []byte(oldFrame))
			} else if _, err := os.Lstat(l.Abs(dir)); !os.IsNotExist(err) {
				t.Fatalf("failed first publication left a visible directory: %v", err)
			}
			beforeRetry, err := l.Store.Slides(ctx, lec.ID)
			wantRows := 2
			if installed {
				wantRows = 1
			}
			if err != nil || len(beforeRetry) != wantRows || beforeRetry[0].RemoteURL != first.RemoteURL {
				t.Fatalf("failed publication changed the slide rows: %+v, %v", beforeRetry, err)
			}
			if journals(t, l) != 0 {
				t.Fatal("failed publication did not settle its journal")
			}
			allow()
			if err := download(); err != nil {
				t.Fatal(err)
			}
			check(dir+"/"+first.Name, []byte(oldFrame))
			check(dir+"/"+second.Name, []byte(newFrame))
			check(dir+"/"+fallback.Name, nil)
			check(dir+"/"+fallback.Name+".part", nil)
			if installed {
				check(dir+"/older-canvas-source.jpg", []byte("saved reference"))
			}
			if err := l.Store.SeedRemoteSlides(ctx, lec.ID, []store.Slide{{Idx: 1, RemoteURL: "https://example.test/stale"}}); err != nil {
				t.Fatal(err)
			}
			rows, err := l.Store.Slides(ctx, lec.ID)
			if err != nil || len(rows) != 3 || rows[0].RemoteURL != first.RemoteURL ||
				rows[1].Path != dir+"/"+second.Name || rows[2].Path != "" || rows[2].RemoteURL != fallback.RemoteURL {
				t.Fatalf("published paths and remote fallback = %+v, %v", rows, err)
			}
			peer, err := store.Open(filepath.Join(t.TempDir(), "index.db"))
			if err != nil {
				t.Fatal(err)
			}
			defer peer.Close()
			copy, err := Open(l.Root, peer)
			if err != nil {
				t.Fatal(err)
			}
			if _, err := copy.Reindex(ctx); err != nil {
				t.Fatal(err)
			}
			rows, err = peer.Slides(ctx, lec.ID)
			if err != nil || len(rows) != 2 || rows[1].Path != dir+"/"+second.Name || !rows[1].IsKey {
				t.Fatalf("rebuilt inventory = %+v, %v", rows, err)
			}
		})
	}
}

func TestSlideDownloadLeaseIsScopedToTheLecture(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	if err := l.Store.UpsertLectures(ctx, []store.Lecture{{ID: "two", CourseID: "os", Title: "下一节"}}); err != nil {
		t.Fatal(err)
	}
	inputs := []courses.SlideDownload{{Name: "sample.jpg", TSec: 3}}
	write := func(targets []courses.SlideDownloadTarget) error {
		return os.WriteFile(targets[0].Destination, []byte("frame"), 0600)
	}
	err := l.DownloadSlides(ctx, "one", inputs, func(blocked []courses.SlideDownloadTarget) error {
		if err := write(blocked); err != nil {
			return err
		}
		if err := l.DownloadSlides(ctx, "one", inputs, write); !errors.Is(err, canvas.ErrStudyConflict) {
			t.Fatalf("competing download acquired the active lease: %v", err)
		}
		if _, err := l.RemoveAsset(ctx, "one", "slides"); !errors.Is(err, canvas.ErrStudyConflict) {
			t.Fatalf("deletion acquired the active lease: %v", err)
		}
		reopened, err := Open(l.Root, l.Store)
		if err != nil {
			return err
		}
		if err := reopened.DownloadSlides(ctx, "two", inputs, write); err != nil {
			return err
		}
		if b, err := os.ReadFile(blocked[0].Destination); err != nil || string(b) != "frame" {
			t.Fatalf("recovery removed an active stage: %q, %v", b, err)
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	if journals(t, l) != 0 {
		t.Fatal("finished downloads left journals")
	}
}

func TestSlideDownloadRecoverySettlesAnAddedFrame(t *testing.T) {
	for _, alreadyRestored := range []bool{false, true} {
		name := "interrupted publication"
		if alreadyRestored {
			name = "interrupted rollback"
		}
		t.Run(name, func(t *testing.T) {
			l, _ := reviewFixture(t)
			ctx := t.Context()
			old := []courses.SlideDownload{{Name: "existing.jpg", TSec: 4}}
			if err := l.DownloadSlides(ctx, "one", old, func(targets []courses.SlideDownloadTarget) error {
				return os.WriteFile(targets[0].Destination, []byte("old frame"), 0600)
			}); err != nil {
				t.Fatal(err)
			}
			root, err := os.OpenRoot(l.Root)
			if err != nil {
				t.Fatal(err)
			}
			defer root.Close()
			pending, err := l.BeginSlideDownload(ctx, root, "one", []courses.SlideDownload{{Name: "added.png"}})
			if err != nil {
				t.Fatal(err)
			}
			defer pending.Lease.Close()
			mirror := pending.Mirror
			stage := mirror.J.CoursewareStage
			ready, installed := stage+"/output/added.png", pending.Dir+"/added.png"
			if err := root.WriteFile(ready, []byte("new frame"), 0600); err != nil {
				t.Fatal(err)
			}
			if err := mirror.Move(root, ready, installed); err != nil {
				t.Fatal(err)
			}
			index := pending.Dir + "/" + courses.SlideIndexName
			if err := mirror.ReplaceRooted(root, index, pending.OldIndex, []byte("{}")); err != nil {
				t.Fatal(err)
			}
			if alreadyRestored {
				for i := len(mirror.J.Entries) - 1; i >= 0; i-- {
					if err := l.RestoreEntry(ctx, mirror.J.Entries[i], stage, false); err != nil {
						t.Fatal(err)
					}
				}
				if err := l.DiscardCoursewareStage(stage); err != nil {
					t.Fatal(err)
				}
			}
			if err := pending.Lease.Close(); err != nil {
				t.Fatal(err)
			}
			if _, err := Open(l.Root, l.Store); err != nil {
				t.Fatal(err)
			}
			if b, err := root.ReadFile(index); err != nil || !bytes.Equal(b, pending.OldIndex) {
				t.Fatalf("recovering the slide index = %s, %v", b, err)
			}
			for _, removed := range []string{stage, installed} {
				if _, err := root.Lstat(removed); !os.IsNotExist(err) {
					t.Fatalf("recovery retained %s: %v", removed, err)
				}
			}
			if b, err := root.ReadFile(pending.Dir + "/existing.jpg"); err != nil || string(b) != "old frame" || journals(t, l) != 0 {
				t.Fatalf("existing frame lost or recovery did not settle: %q, %v", b, err)
			}
		})
	}
}

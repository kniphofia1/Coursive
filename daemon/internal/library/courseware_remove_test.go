package library

import (
	"bytes"
	"errors"
	"os"
	"path"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/courses"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func TestCoursewareRemovalRollsBackAllFilesAfterRejectedCommit(t *testing.T) {
	for _, mode := range []string{"one", "courseware", "parse"} {
		t.Run(mode, func(t *testing.T) {
			l, _ := reviewFixture(t)
			ctx := t.Context()
			var paths []string
			originals := map[string][]byte{}
			for _, name := range []string{"讲义一.pdf", "讲义二.pdf"} {
				a, err := l.ImportCourseware(ctx, "one", name, strings.NewReader(name), 1024)
				if err != nil {
					t.Fatal(err)
				}
				changed, err := l.GenerateCourseware(ctx, a, 1024, func(_, out string) (int, string, error) {
					return writeCoursewareFixture(out, name)
				})
				if err != nil || !changed {
					t.Fatalf("parse = %t, %v", changed, err)
				}
				a, err = l.CoursewareAt(ctx, "one", a.Path)
				if err != nil {
					t.Fatal(err)
				}
				paths = append(paths, a.Path)
				for _, file := range []string{a.Path, canvas.CoursewareInfo(a).Parse.MD} {
					originals[file], err = os.ReadFile(l.Abs(file))
					if err != nil {
						t.Fatal(err)
					}
				}
			}
			lec, err := l.Store.Lecture(ctx, "one")
			if err != nil {
				t.Fatal(err)
			}
			manifest := l.Abs(lec.Dir + "/lecture.json")
			previous, err := os.ReadFile(manifest)
			if err != nil {
				t.Fatal(err)
			}
			remove := func() (int64, error) {
				if mode == "one" {
					return l.RemoveCourseware(ctx, "one", paths[0])
				}
				return l.RemoveAsset(ctx, "one", mode)
			}
			allow := rejectMirrorCommit(t, l.Store.DB, "DELETE ON assets WHEN OLD.kind = 'courseware'")
			freed, err := remove()
			requireMirrorCommitFailure(t, err)
			for file, want := range originals {
				if got, err := os.ReadFile(l.Abs(file)); err != nil || !bytes.Equal(got, want) {
					t.Fatalf("rejected removal changed %s: %q, %v", file, got, err)
				}
			}
			if got, err := os.ReadFile(manifest); err != nil || !bytes.Equal(got, previous) || freed != 0 || journals(t, l) != 0 {
				t.Fatalf("rejected removal changed metadata or reported freed bytes: %d, %v", freed, err)
			}
			allow()
			var wantFreed int64
			for i, p := range paths {
				if mode == "courseware" || (mode == "one" && i == 0) {
					wantFreed += l.DiskUsage(p)
				}
				if mode != "one" || i == 0 {
					wantFreed += l.DiskUsage(canvas.ParsedDir(p))
				}
			}
			if freed, err := remove(); err != nil || freed != wantFreed {
				t.Fatalf("retry = %d, %v, want %d freed bytes", freed, err, wantFreed)
			}
			for i, p := range paths {
				removed := mode == "courseware" || (mode == "one" && i == 0)
				if _, err := os.Stat(l.Abs(p)); (removed && !os.IsNotExist(err)) || (!removed && err != nil) {
					t.Fatalf("original %s, expected removed=%t: %v", p, removed, err)
				}
				if removed || mode == "parse" {
					if _, err := os.Stat(l.Abs(canvas.ParsedDir(p))); !os.IsNotExist(err) {
						t.Fatalf("derived tree remains: %s, %v", p, err)
					}
				}
			}
			if err := l.Store.DeleteAssets(ctx, "one", "courseware"); err != nil {
				t.Fatal(err)
			}
			if _, err := l.Reindex(ctx); err != nil {
				t.Fatal(err)
			}
			wantAssets := map[string]int{"one": 1, "courseware": 0, "parse": 2}[mode]
			assets, err := l.Courseware(ctx, "one")
			if err != nil || len(assets) != wantAssets {
				t.Fatalf("reindexed assets = %v, %v, want %d", assets, err, wantAssets)
			}
			if mode == "parse" {
				for _, a := range assets {
					if meta := canvas.CoursewareInfo(a); meta.Parse != nil || meta.ParseInput != "" {
						t.Fatalf("reindex restored cleared parse metadata: %+v", meta)
					}
				}
			}
		})
	}
}

func TestCoursewareRemovalRecoversInterruptedSettlement(t *testing.T) {
	for _, scenario := range []string{"uncommitted", "already restored", "committed", "conflict"} {
		t.Run(scenario, func(t *testing.T) {
			l, _ := reviewFixture(t)
			ctx := t.Context()
			a, err := l.ImportCourseware(ctx, "one", "讲义.pdf", strings.NewReader("original"), 1024)
			if err != nil {
				t.Fatal(err)
			}
			course, lec, _, err := l.EnsureLecture(ctx, "one")
			if err != nil {
				t.Fatal(err)
			}
			root, err := os.OpenRoot(l.Root)
			if err != nil {
				t.Fatal(err)
			}
			defer root.Close()
			changes := []store.CourseAssetChange{{Before: &a}}
			manifest, err := l.LectureAssetManifest(ctx, root, course, lec, changes, true)
			if err != nil {
				t.Fatal(err)
			}
			parent := path.Dir(a.Path)
			if scenario == "committed" || scenario == "uncommitted" {
				// Media removal stores its recovery directory at lecture level.
				parent = lec.Dir
			}
			mirror, lease, err := l.BeginCoursewareStage(ctx, root, parent, courses.RemoveArtifactStage)
			if err != nil {
				t.Fatal(err)
			}
			defer lease.Close()
			staged := mirror.J.CoursewareStage + "/item-0"
			publish := func() error {
				if err := mirror.Move(root, a.Path, staged); err != nil {
					return err
				}
				return mirror.ReplaceRooted(root, manifest.Path, manifest.Before, manifest.After)
			}
			if scenario == "committed" {
				err = l.Store.CommitCourseFiles(ctx, mirror.Token(), changes, nil, publish)
			} else {
				err = publish()
			}
			if err != nil {
				t.Fatal(err)
			}
			switch scenario {
			case "already restored":
				for i := len(mirror.J.Entries) - 1; i >= 0; i-- {
					if err := l.RestoreEntry(ctx, mirror.J.Entries[i], mirror.J.CoursewareStage, false); err != nil {
						t.Fatal(err)
					}
				}
				if err := l.DiscardCoursewareStage(mirror.J.CoursewareStage); err != nil {
					t.Fatal(err)
				}
			case "conflict":
				if err := root.WriteFile(a.Path, []byte("independent edit"), 0600); err != nil {
					t.Fatal(err)
				}
			}
			if err := lease.Close(); err != nil {
				t.Fatal(err)
			}
			if _, err := Open(l.Root, l.Store); err != nil {
				t.Fatal(err)
			}
			wantManifest := manifest.Before
			if scenario == "committed" {
				wantManifest = manifest.After
			}
			if data, err := root.ReadFile(manifest.Path); err != nil || !bytes.Equal(wantManifest, data) {
				t.Fatalf("recovered manifest changed: %v", err)
			}
			switch scenario {
			case "committed":
				if _, err := root.Lstat(a.Path); !os.IsNotExist(err) {
					t.Fatalf("committed removal was reversed: %v", err)
				}
			case "conflict":
				if data, err := root.ReadFile(a.Path); err != nil || string(data) != "independent edit" {
					t.Fatalf("recovery changed independent edit: %q, %v", data, err)
				}
				if data, err := root.ReadFile(staged); err != nil || string(data) != "original" {
					t.Fatalf("recovery failed to retain original: %q, %v", data, err)
				}
				if _, err := root.Lstat(courses.JournalDir + "/" + mirror.Token() + ".conflict"); err != nil {
					t.Fatal("missing conflict journal", err)
				}
				var pending *courses.MirrorRepairPending
				if _, err := l.RepairAndReindex(ctx); !errors.As(err, &pending) || !strings.Contains(pending.Error(), staged) {
					t.Fatalf("staged path was not reported: %v", err)
				}
				savedEdit := path.Join(lec.Dir, "saved-edit.pdf")
				if err := root.Rename(a.Path, savedEdit); err != nil {
					t.Fatal(err)
				}
				if _, err := l.RepairAndReindex(ctx); err != nil {
					t.Fatal(err)
				}
				for rel, want := range map[string]string{a.Path: "original", savedEdit: "independent edit"} {
					if data, err := root.ReadFile(rel); err != nil || string(data) != want {
						t.Fatalf("file %q after repair: %q, %v", rel, data, err)
					}
				}
			default:
				if data, err := root.ReadFile(a.Path); err != nil || string(data) != "original" {
					t.Fatalf("recovered original = %q, %v", data, err)
				}
			}
			if _, err := root.Lstat(mirror.J.CoursewareStage); !os.IsNotExist(err) || journals(t, l) != 0 {
				t.Fatalf("recovery left a stage or journal: %v", err)
			}
		})
	}
}

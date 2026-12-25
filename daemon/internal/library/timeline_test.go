package library

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"path"
	"slices"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/courses"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func TestTimelineRoundTrip(t *testing.T) {
	chs := courses.ParseTimeline("1. 00:10-05:30：课程定位与考核说明\n- 05:00-40:00: 板块构造\n乱七八糟的一行\n40:00-95:30：洋中脊  扩张\n")
	if len(chs) != 3 {
		t.Fatalf("parsed %d chapters", len(chs))
	}
	out, err := courses.NormalizeTimeline(chs, 100*60*1000)
	if err != nil {
		t.Fatal(err)
	}
	if out[0].StartMs != 0 || out[0].EndMs != 5*60*1000 || out[1].EndMs != 40*60*1000 || out[2].EndMs != 100*60*1000 {
		t.Fatalf("not tiled: %+v", out)
	}
	if out[2].Title != "洋中脊 扩张" {
		t.Fatalf("title %q", out[2].Title)
	}
	want := "00:00-05:00：课程定位与考核说明\n05:00-40:00：板块构造\n40:00-100:00：洋中脊 扩张\n"
	if got := courses.FormatTimeline(out); got != want {
		t.Fatalf("format:\n%s", got)
	}
	if _, err := courses.NormalizeTimeline(nil, 0); err == nil {
		t.Fatal("empty outline accepted")
	}
}

func TestTimelineCommitFailurePreservesFileAndIndex(t *testing.T) {
	for _, remove := range []bool{false, true} {
		name := "save"
		if remove {
			name = "delete"
		}
		t.Run(name, func(t *testing.T) {
			l, _ := reviewFixture(t)
			ctx := context.Background()
			lec, err := l.Store.Lecture(ctx, "one")
			if err != nil {
				t.Fatal(err)
			}
			original, err := l.SaveTimeline(ctx, lec.ID, []store.Chapter{{Title: "第一版"}})
			if err != nil {
				t.Fatal(err)
			}
			file := l.Abs(path.Join(lec.Dir, "timeline.txt"))
			raw, err := os.ReadFile(file)
			if err != nil {
				t.Fatal(err)
			}
			manifest := l.Abs(path.Join(lec.Dir, "lecture.json"))
			originalManifest, err := os.ReadFile(manifest)
			if err != nil {
				t.Fatal(err)
			}
			allowCommit := rejectMirrorCommit(t, l.Store.DB, "DELETE ON timeline")
			change := func() error {
				if remove {
					return l.DeleteTimeline(ctx, lec.ID)
				}
				_, err := l.SaveTimeline(ctx, lec.ID, []store.Chapter{{Title: "第二版"}})
				return err
			}
			requireMirrorCommitFailure(t, change())
			kept, err := os.ReadFile(file)
			if err != nil || string(kept) != string(raw) {
				t.Fatalf("timeline file changed: %q, %v", kept, err)
			}
			if got, err := os.ReadFile(manifest); err != nil || string(got) != string(originalManifest) {
				t.Fatalf("manifest changed: %q, %v", got, err)
			}
			index, err := l.Store.Timeline(ctx, lec.ID)
			if err != nil || !slices.Equal(index, original) {
				t.Fatalf("timeline index changed: %+v, %v", index, err)
			}
			if n := journals(t, l); n != 0 {
				t.Fatalf("rollback left %d journals", n)
			}
			allowCommit()
			if err := change(); err != nil {
				t.Fatal(err)
			}
			if _, err := l.Reindex(ctx); err != nil {
				t.Fatal(err)
			}
			index, err = l.Store.Timeline(ctx, lec.ID)
			if err != nil || remove && len(index) != 0 || !remove && (len(index) != 1 || index[0].Title != "第二版") {
				t.Fatalf("retry or reindex failed: %+v, %v", index, err)
			}
		})
	}
}

func TestTimelineDeleteRefusesDirectoryInPlaceOfFile(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := context.Background()
	original, err := l.SaveTimeline(ctx, "one", []store.Chapter{{Title: "第一版"}})
	if err != nil {
		t.Fatal(err)
	}
	lec, err := l.Store.Lecture(ctx, "one")
	if err != nil {
		t.Fatal(err)
	}
	timeline := l.Abs(path.Join(lec.Dir, "timeline.txt"))
	if err := os.Remove(timeline); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(timeline, 0700); err != nil {
		t.Fatal(err)
	}
	if err := l.DeleteTimeline(ctx, lec.ID); err == nil {
		t.Fatal("deleted a directory in place of a timeline")
	}
	index, err := l.Store.Timeline(ctx, lec.ID)
	if err != nil || !slices.Equal(index, original) {
		t.Fatalf("timeline index changed: %+v, %v", index, err)
	}
}

func TestTimelineEditLeavesFilesAndIndexIntactWhenManifestIsDamaged(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := context.Background()
	original, err := l.SaveTimeline(ctx, "one", []store.Chapter{{Title: "第一版"}})
	if err != nil {
		t.Fatal(err)
	}
	lec, err := l.Store.Lecture(ctx, "one")
	if err != nil {
		t.Fatal(err)
	}
	timeline := l.Abs(path.Join(lec.Dir, "timeline.txt"))
	raw, err := os.ReadFile(timeline)
	if err != nil {
		t.Fatal(err)
	}
	manifest := l.Abs(path.Join(lec.Dir, "lecture.json"))
	if err := os.WriteFile(manifest, []byte("{invalid"), 0600); err != nil {
		t.Fatal(err)
	}
	for _, attempt := range []struct {
		name string
		edit func() error
	}{
		{"replace", func() error {
			_, err := l.SaveTimeline(ctx, lec.ID, []store.Chapter{{Title: "第二版"}})
			return err
		}},
		{"delete", func() error { return l.DeleteTimeline(ctx, lec.ID) }},
	} {
		t.Run(attempt.name, func(t *testing.T) {
			if err := attempt.edit(); !errors.Is(err, canvas.ErrStudyInvalid) {
				t.Fatalf("damaged manifest edit error: %v", err)
			}
			if got, err := os.ReadFile(timeline); err != nil || string(got) != string(raw) {
				t.Fatalf("failed edit changed outline file: %q, %v", got, err)
			}
			if got, err := l.Store.Timeline(ctx, lec.ID); err != nil || !slices.Equal(got, original) {
				t.Fatalf("failed edit changed outline index: %+v, %v", got, err)
			}
		})
	}
}

func TestReindexRequiresConfirmedTimelineWithdrawal(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := context.Background()
	want, err := l.SaveTimeline(ctx, "one", []store.Chapter{{Title: "第一版"}})
	if err != nil {
		t.Fatal(err)
	}
	lec, err := l.Store.Lecture(ctx, "one")
	if err != nil {
		t.Fatal(err)
	}
	file := l.Abs(lec.Dir + "/" + courses.TimelineFilename)
	manifest := l.Abs(lec.Dir + "/lecture.json")
	putManifest := func(raw string) {
		t.Helper()
		if err := os.WriteFile(manifest, []byte(raw), 0600); err != nil {
			t.Fatal(err)
		}
	}
	assertIndexed := func(want []store.Chapter) {
		t.Helper()
		if _, err := l.Reindex(ctx); err != nil {
			t.Fatal(err)
		}
		if got, err := l.Store.Timeline(ctx, lec.ID); err != nil || !slices.Equal(got, want) {
			t.Fatalf("timeline = %+v, %v, want %+v", got, err, want)
		}
	}
	const deleted = `{"id":"one","course_id":"os","schema":"coursive/lecture@1","timeline":""}`
	putManifest(deleted)
	assertIndexed(want)
	if err := os.Remove(file); err != nil {
		t.Fatal(err)
	}
	const declared = `{"id":"one","course_id":"os","timeline":"timeline.txt"}`
	putManifest(declared)
	if err := l.WriteLectureJSON(ctx, lec.ID); err != nil {
		t.Fatal(err)
	}
	assertIndexed(want)
	for _, raw := range []string{
		`{"id":"one","course_id":"os"}`,
		`{"id":"one","course_id":"os","timeline":null}`,
		`{"id":"one","course_id":"different","timeline":""}`,
		`{"id":"one","course_id":"os","schema":"coursive/lecture@2","timeline":""}`,
		`{invalid`,
	} {
		putManifest(raw)
		assertIndexed(want)
	}
	if err := os.Remove(manifest); err != nil {
		t.Fatal(err)
	}
	assertIndexed(want)
	putManifest(deleted)
	assertIndexed(nil)

	// An explicit local delete can publish the withdrawal again if a manifest is missing.
	if err := os.Remove(manifest); err != nil {
		t.Fatal(err)
	}
	if err := l.DeleteTimeline(ctx, lec.ID); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(manifest)
	if err != nil {
		t.Fatal(err)
	}
	var restored courses.LectureManifest
	if err := json.Unmarshal(data, &restored); err != nil || restored.ID != lec.ID ||
		restored.CourseID != lec.CourseID || restored.Schema != courses.LectureManifestSchema ||
		restored.Timeline == nil || *restored.Timeline != "" || len(restored.Files) != 1 {
		t.Fatalf("invalid replacement manifest: %s, %v", data, err)
	}
}

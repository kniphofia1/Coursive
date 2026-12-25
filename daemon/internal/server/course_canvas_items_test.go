package server

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"

	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func TestCourseWorkspacePlacement(t *testing.T) {
	s, call := scheduleFixture(t)
	ctx := context.Background()
	for _, c := range []string{"course-a", "course-b", "course-c"} {
		if err := s.St.UpsertCourse(ctx, store.Course{ID: c, Title: c}); err != nil {
			t.Fatal(err)
		}
	}
	if err := s.St.UpsertLectures(ctx, []store.Lecture{{ID: "lesson", CourseID: "course-b", Title: "Session"}}); err != nil {
		t.Fatal(err)
	}
	nb, err := s.Lib.CreateCanvas(ctx, "Review", []string{"course-a", "course-c"})
	if err != nil {
		t.Fatal(err)
	}
	if _, e := s.Lib.EnsureCourse(ctx, "course-b"); e != nil {
		t.Fatal(e)
	}
	owner := s.courseTarget("course-b")
	if _, err := s.Lib.UploadFolderMaterial(ctx, owner, "handout.md", strings.NewReader("# Methods")); err != nil {
		t.Fatal(err)
	}
	endpoint := "/api/canvases/" + nb.ID + "/course-items"
	for _, data := range []string{
		`{"course_id":"course-b","files":["handout.md","missing.md"]}`,
		`{"course_id":"course-a","lecture_ids":["lesson"]}`,
	} {
		if w := call("POST", endpoint, data); w.Code == 200 {
			t.Fatalf("unexpected placement %s", w.Body)
		}
	}
	check := func(want int, packs []string) {
		t.Helper()
		got, e := s.Lib.CanvasSummaryOf(ctx, nb.ID)
		if e != nil || got.CardCount != want || !slices.Equal(got.PackIDs, packs) {
			t.Fatalf("canvas %+v, %v", got, e)
		}
	}
	check(0, []string{"course-a", "course-c"})
	batches, _ := os.ReadDir(s.Lib.Abs(canvasDir(t, s, nb.ID) + "/study-assets"))
	if len(batches) != 0 {
		t.Fatal("rejected placement retained asset batches", batches)
	}
	t.Run("failed save restores membership and removes new assets", func(t *testing.T) {
		full, err := s.Lib.CreateCanvas(ctx, "Full", []string{"course-a"})
		if err != nil {
			t.Fatal(err)
		}
		raw := strings.TrimPrefix(full.ID, "nb:")
		book := canvas.StandaloneContext(ctx, raw)
		doc, err := s.Lib.StudyCanvas(book, raw)
		if err != nil {
			t.Fatal(err)
		}
		doc.Objects = append(doc.Objects, canvas.StudyObject{ID: "existing", Type: "text", Layer: "main", W: 200, H: 120})
		if err := s.St.UpsertLectures(ctx, []store.Lecture{{ID: "long-title", CourseID: "course-b", Title: strings.Repeat("x", 961)}}); err != nil {
			t.Fatal(err)
		}
		if _, err = s.Lib.SaveStudyCanvas(book, raw, doc); err != nil {
			t.Fatal(err)
		}
		dir := s.Lib.Abs(canvasDir(t, s, raw))
		readMeta := func() []byte {
			t.Helper()
			b, err := os.ReadFile(filepath.Join(dir, "canvas.json"))
			if err != nil {
				t.Fatal(err)
			}
			return b
		}
		before := readMeta()
		// The lecture title exceeds the card limit. Validation runs after staging the file and writing the membership.
		w := call("POST", "/api/canvases/"+full.ID+"/course-items", `{"course_id":"course-b","lecture_ids":["long-title"],"files":["handout.md"]}`)
		if w.Code != 400 || !strings.Contains(w.Body.String(), "卡片或素材引用") || !bytes.Equal(before, readMeta()) {
			t.Fatalf("rollback: %d %s", w.Code, w.Body)
		}
		got, err := s.Lib.StudyCanvas(book, raw)
		if err != nil || len(got.Objects) != len(doc.Objects) {
			t.Fatalf("persisted cards: %d, %v", len(got.Objects), err)
		}
		assets, err := os.ReadDir(filepath.Join(dir, "study-assets"))
		if (err != nil && !os.IsNotExist(err)) || len(assets) != 0 {
			t.Fatal("staged assets", assets, err)
		}
		for _, id := range []string{"course-a", "course-b"} {
			if listedCourseCanvas(t, call("GET", "/api/canvases?pack_id="+id, "").Body.Bytes(), full.ID) != (id == "course-a") {
				t.Fatal("rolled back membership", id)
			}
		}
	})
	data := `{"course_id":"course-b","lecture_ids":["lesson"],"files":["handout.md"]}`
	for range 2 {
		w := call("POST", endpoint, data)
		if w.Code != 200 {
			t.Fatalf("%d %s", w.Code, w.Body)
		}
		check(2, []string{"course-a", "course-c", "course-b"})
	}
	for _, id := range []string{"course-a", "course-b", "course-c"} {
		w := call("GET", "/api/canvases?pack_id="+id, "")
		if w.Code != 200 || !listedCourseCanvas(t, w.Body.Bytes(), nb.ID) {
			t.Fatal(w.Code, w.Body)
		}
	}
	folder, err := s.Lib.CanvasFolder(ctx, nb.ID, "")
	if err != nil || folder.Owner != s.courseTarget("course-a") {
		t.Fatalf("material folder rebound %+v %v", folder, err)
	}
}
func listedCourseCanvas(t *testing.T, data []byte, id string) bool {
	t.Helper()
	var canvases []canvas.CanvasSummary
	if err := json.Unmarshal(data, &canvases); err != nil {
		t.Fatal(err)
	}
	return slices.ContainsFunc(canvases, func(c canvas.CanvasSummary) bool { return c.ID == id })
}

func TestLocalCourseDiscoveryPublishesAfterIndexing(t *testing.T) {
	s, call := scheduleFixture(t)
	ctx := context.Background()
	events, stop := s.Bus.Subscribe()
	defer stop()
	var ids []string
	seedCourse(t, s, "arrived", "Incoming")
	if _, e := s.St.DB.Exec("DELETE FROM courses WHERE id='arrived'"); e != nil {
		t.Fatal(e)
	}
	s.refreshLocalCourses(ctx, &ids)
	if len(events) != 1 || !strings.Contains(string(<-events), "library_changed") || !slices.Equal(ids, []string{"arrived"}) {
		t.Fatal("course discovery", ids)
	}
	s.refreshLocalCourses(ctx, &ids)
	if len(events) != 0 {
		t.Fatal("idle discovery emitted events")
	}
	if e := s.St.UpsertCourse(ctx, store.Course{ID: "external-index", Title: "External"}); e != nil {
		t.Fatal(e)
	}
	s.refreshLocalCourses(ctx, &ids)
	if len(events) != 1 || !strings.Contains(string(<-events), "library_changed") {
		t.Fatal("external catalog addition")
	}
	if w := call("POST", "/api/library/reindex", ""); w.Code != 200 || len(events) != 1 || !strings.Contains(string(<-events), "library_changed") {
		t.Fatalf("reindex: %d %s", w.Code, w.Body)
	}
}

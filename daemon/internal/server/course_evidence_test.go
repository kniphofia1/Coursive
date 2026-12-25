package server

import (
	"github.com/walkerkiller/coursive/daemon/internal/store"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestCourseReadRedeemsInStandardProposal(t *testing.T) {
	s := folderIntegratedServer(t, t.TempDir())
	s.HostKey = "fixture-host"
	ctx := s.Ctx
	if e := s.St.UpsertCourse(ctx, store.Course{ID: "course", Title: "Course"}); e != nil {
		t.Fatal(e)
	}
	if e := s.St.UpsertLectures(ctx, []store.Lecture{{ID: "lesson", CourseID: "course", Title: "Lesson"}}); e != nil {
		t.Fatal(e)
	}
	a, e := s.Lib.ImportCourseware(ctx, "lesson", "reading.pdf", strings.NewReader("PDF fixture"), 1024)
	if e != nil {
		t.Fatal(e)
	}
	if _, e = s.Lib.GenerateCourseware(ctx, a, 1024, func(_, out string) (int, string, error) {
		if err := os.Mkdir(out, 0700); err != nil {
			return 0, "", err
		}
		return 1, "fixture", os.WriteFile(filepath.Join(out, "full.md"), []byte("😀learning material"), 0600)
	}); e != nil {
		t.Fatal(e)
	}
	canvas, e := s.Lib.CanvasForLecture(ctx, "lesson")
	if e != nil {
		t.Fatal(e)
	}
	doc, e := s.Lib.StudyCanvas(ctx, "lesson")
	if e != nil {
		t.Fatal(e)
	}
	base := "/api/canvases/" + url.PathEscape(canvas)
	call := drawerTestClient(t, s)
	call("PUT", base+"/sessions/chat", nil, 200)
	run := "?session=chat&turn=first&run=run1&edit=1&auto_apply=1"
	part := call("POST", base+"/workspace/read_course_source"+run, map[string]any{"source": map[string]any{"lecture_id": "lesson", "path": a.Path}, "offset": 2, "limit": 8}, 200)
	anchor := part["anchor"].(map[string]any)
	if anchor["start"] != float64(2) || anchor["end"] != float64(10) || anchor["quote"] != "learning" || part["source_token"] == nil {
		t.Fatal(part)
	}
	op := map[string]any{"op": "add", "id": "summary", "title": "Summary", "text": "Reviewed", "layer": "main", "x": 300, "y": 50, "sources": []any{part["source_token"]}}
	proposal := map[string]any{"base": doc.BaseHash, "title": "Draft", "operations": []any{op}, "stage_only": true}
	call("POST", base+"/workspace/propose"+strings.Replace(run, "run1", "run2", 1), proposal, 403)
	receipt := call("POST", base+"/workspace/propose"+run, proposal, 200)
	if receipt["state"] != "pending" {
		t.Fatal(receipt)
	}
}

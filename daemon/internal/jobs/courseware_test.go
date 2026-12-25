package jobs

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/events"
	"github.com/walkerkiller/coursive/daemon/internal/library"
	"github.com/walkerkiller/coursive/daemon/internal/mineru"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func TestParseJobAnnouncesOnlyPublishedResults(t *testing.T) {
	ctx := t.Context()
	root := t.TempDir()
	st, err := store.Open(filepath.Join(root, "library.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	if err := st.UpsertCourse(ctx, store.Course{ID: "course", Title: "课"}); err != nil {
		t.Fatal(err)
	}
	if err := st.UpsertLectures(ctx, []store.Lecture{{ID: "lecture", CourseID: "course", Title: "节次"}}); err != nil {
		t.Fatal(err)
	}
	lib, err := library.Open(root, st)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := lib.ImportCourseware(ctx, "lecture", "讲义.pdf", strings.NewReader("fixture"), 1024); err != nil {
		t.Fatal(err)
	}
	lecture, err := st.Lecture(ctx, "lecture")
	if err != nil {
		t.Fatal(err)
	}
	manifest := lib.Abs(lecture.Dir + "/lecture.json")
	original, err := os.ReadFile(manifest)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(manifest, []byte("{invalid"), 0o600); err != nil {
		t.Fatal(err)
	}
	bus := events.New()
	stream, unsubscribe := bus.Subscribe()
	defer unsubscribe()
	manager := New(st, lib, nil, nil, nil, bus)
	manager.ParseCourseware = func(_ context.Context, _, out string, _ mineru.Progress) (int, string, error) {
		if err := os.MkdirAll(out, 0o700); err != nil {
			return 0, "", err
		}
		return 2, "fixture", os.WriteFile(filepath.Join(out, "full.md"), []byte("解析正文"), 0o600)
	}
	job := store.Job{LectureID: "lecture", CourseID: "course", Kind: "parse"}
	progress := func(func(*store.Job)) {}
	if err := manager.runParse(ctx, job, progress); err == nil || !strings.Contains(err.Error(), "保存解析状态失败") {
		t.Fatalf("parse with a failed publication = %v", err)
	}
	select {
	case msg := <-stream:
		t.Fatalf("published an uncommitted result: %s", msg)
	default:
	}
	if err := os.WriteFile(manifest, original, 0o600); err != nil {
		t.Fatal(err)
	}
	if err := manager.runParse(ctx, job, progress); err != nil {
		t.Fatal(err)
	}
	select {
	case msg := <-stream:
		if !strings.Contains(string(msg), `"type":"lecture_changed"`) {
			t.Fatalf("unexpected event: %s", msg)
		}
	default:
		t.Fatal("published result did not refresh the lecture")
	}
	assets, err := lib.Courseware(ctx, "lecture")
	if err != nil || len(assets) != 1 {
		t.Fatalf("assets = %+v, %v", assets, err)
	}
	if p := canvas.CoursewareInfo(assets[0]).Parse; p == nil || p.State != "done" || p.Pages != 2 {
		t.Fatalf("parse = %+v", p)
	}
}

func TestQueuedParseKeepsHistoricalTextAcrossRestart(t *testing.T) {
	ctx := t.Context()
	root := t.TempDir()
	dbPath := filepath.Join(root, "library.db")
	st, err := store.Open(dbPath)
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	if err := st.UpsertCourse(ctx, store.Course{ID: "course", Title: "课"}); err != nil {
		t.Fatal(err)
	}
	if err := st.UpsertLectures(ctx, []store.Lecture{{ID: "lecture", CourseID: "course", Title: "节次"}}); err != nil {
		t.Fatal(err)
	}
	lib, err := library.Open(root, st)
	if err != nil {
		t.Fatal(err)
	}
	old, err := lib.ImportCourseware(ctx, "lecture", "旧课件.pdf", strings.NewReader("old bytes"), 1024)
	if err != nil {
		t.Fatal(err)
	}
	dir := canvas.ParsedDir(old.Path)
	if err := os.MkdirAll(lib.Abs(dir), 0o700); err != nil {
		t.Fatal(err)
	}
	legacy := dir + "/full.md"
	if err := os.WriteFile(lib.Abs(legacy), []byte("历史文本"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := lib.SetParse(ctx, old, &canvas.ParseInfo{State: "done", MD: legacy}); err != nil {
		t.Fatal(err)
	}
	if _, err := lib.ImportCourseware(ctx, "lecture", "新课件.pdf", strings.NewReader("new bytes"), 1024); err != nil {
		t.Fatal(err)
	}
	manager := New(st, lib, nil, nil, nil, events.New())
	var parsed []string
	parse := func(_ context.Context, file, out string, _ mineru.Progress) (int, string, error) {
		parsed = append(parsed, filepath.Base(file))
		if err := os.Mkdir(out, 0o700); err != nil {
			return 0, "", err
		}
		return 1, "fixture", os.WriteFile(filepath.Join(out, "full.md"), []byte("重新核对"), 0o600)
	}
	manager.ParseCourseware = parse
	progress := func(func(*store.Job)) {}
	auto, err := manager.EnqueueAutoParse(ctx, "lecture")
	if err != nil || len(auto) != 1 {
		t.Fatal(auto, err)
	}
	if err := manager.runParse(ctx, auto[0], progress); err != nil || len(parsed) != 1 || parsed[0] != "新课件.pdf" {
		t.Fatalf("automatic parse = %v, %v", parsed, err)
	}
	if _, err := lib.ImportCourseware(ctx, "lecture", "补充.pdf", strings.NewReader("extra bytes"), 1024); err != nil {
		t.Fatal(err)
	}
	if _, err := manager.Enqueue(ctx, "lecture", []string{"parse"}); err != nil {
		t.Fatal(err)
	}
	if _, err := manager.EnqueueAutoParse(ctx, "lecture"); err != nil {
		t.Fatal(err)
	}
	if err := st.Close(); err != nil {
		t.Fatal(err)
	}
	reopened, err := store.Open(dbPath)
	if err != nil {
		t.Fatal(err)
	}
	defer reopened.Close()
	lib, err = library.Open(root, reopened)
	if err != nil {
		t.Fatal(err)
	}
	manager = New(reopened, lib, nil, nil, nil, events.New())
	manager.ParseCourseware = parse
	persisted, err := reopened.Job(ctx, auto[0].ID)
	if err != nil {
		t.Fatal(err)
	}
	if err := manager.runParse(ctx, persisted, progress); err != nil || len(parsed) != 2 || parsed[1] != "补充.pdf" {
		t.Fatalf("explicit parse after restart = %v, %v", parsed, err)
	}
	if b, err := os.ReadFile(lib.Abs(legacy)); err != nil || string(b) != "历史文本" {
		t.Fatalf("historical file changed = %q, %v", b, err)
	}
}

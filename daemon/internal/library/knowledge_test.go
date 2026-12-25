package library

import (
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/export"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func TestKnowledgeDocs(t *testing.T) {
	lib, ctx := newTestLibrary(t)
	st := lib.Store
	must := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	must(st.UpsertCourse(ctx, store.Course{ID: "C1", Title: "海洋地质学", Teacher: "张三"}))
	must(st.UpsertCourse(ctx, store.Course{ID: "C2", Title: "空课程"}))
	must(st.UpsertLectures(ctx, []store.Lecture{
		{ID: "L1", CourseID: "C1", Title: "第一讲", Date: "2026-09-10"},
		{ID: "L2", CourseID: "C1", Title: "第二讲", Date: "2026-09-17"},
	}))
	for _, id := range []string{"L1", "L2"} {
		_, _, _, err := lib.EnsureLecture(ctx, id)
		must(err)
	}
	must(lib.SaveTranscript(ctx, "L1", []store.Segment{{Idx: 0, StartMs: 0, EndMs: 5000, Text: "今天讲板块构造"}}, "test"))
	note, err := lib.SaveNote(ctx, store.Note{LectureID: "L1", Title: "板块构造",
		Body: "[12:03] 洋中脊 \\(v=\\frac{d}{t}\\) ![PPT 12](coursive://slide/L1/12) [这里](coursive://seek?t=5)\n"})
	must(err)
	_, err = lib.SaveNote(ctx, store.Note{Title: "随手记", Body: "不属于课程"})
	must(err)

	docs, err := lib.KnowledgeDocs(ctx, export.KnowledgeScope{})
	must(err)
	var keys []string
	seen := map[string]bool{"": true}
	for _, d := range docs {
		if !seen[d.Parent] {
			t.Fatalf("%s comes before its parent %s", d.Key, d.Parent)
		}
		seen[d.Key] = true
		keys = append(keys, d.Key)
	}
	// L2 has neither notes nor a transcript, C2 nothing at all.
	if got := strings.Join(keys, ","); !strings.HasPrefix(got, "course:C1,lecture:L1,note:"+note.ID+",transcript:L1,note:") || strings.Contains(got, "L2") || strings.Contains(got, "C2") {
		t.Fatal(got)
	}
	body := docs[2].Body
	for _, want := range []string{"[12:03] 洋中脊", `$v=\frac{d}{t}$`, "PPT 12", "这里"} {
		if !strings.Contains(body, want) {
			t.Errorf("note body lacks %q:\n%s", want, body)
		}
	}
	for _, bad := range []string{"coursive-app://", "coursive://", "](", "!["} {
		if strings.Contains(body, bad) {
			t.Errorf("note body keeps %q:\n%s", bad, body)
		}
	}
	if !docs[0].Container || !docs[1].Container || docs[2].Container || !strings.Contains(docs[3].Body, "今天讲板块构造") {
		t.Fatalf("%+v", docs[:4])
	}
}

func TestKnowledgeDocsScope(t *testing.T) {
	lib, ctx := newTestLibrary(t)
	st := lib.Store
	must := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	must(st.UpsertCourse(ctx, store.Course{ID: "C1", Title: "海洋地质学"}))
	must(st.UpsertCourse(ctx, store.Course{ID: "C2", Title: "流体力学"}))
	must(st.UpsertLectures(ctx, []store.Lecture{
		{ID: "L1", CourseID: "C1", Title: "第一讲"},
		{ID: "L2", CourseID: "C2", Title: "第一讲"},
	}))
	for _, id := range []string{"L1", "L2"} {
		_, _, _, err := lib.EnsureLecture(ctx, id)
		must(err)
		must(lib.SaveTranscript(ctx, id, []store.Segment{{Idx: 0, StartMs: 0, EndMs: 5000, Text: "转写"}}, "test"))
	}
	_, err := lib.SaveNote(ctx, store.Note{LectureID: "L2", Title: "笔记", Body: "内容"})
	must(err)
	_, err = lib.SaveNote(ctx, store.Note{Title: "随手记", Body: "不属于课程"})
	must(err)

	keys := func(scope export.KnowledgeScope) string {
		t.Helper()
		docs, err := lib.KnowledgeDocs(ctx, scope)
		must(err)
		var out []string
		for _, d := range docs {
			out = append(out, strings.SplitN(d.Key, ":", 2)[0])
		}
		return strings.Join(out, ",")
	}
	// Only C2, so its lecture with the note stays; the loose note always goes.
	if got := keys(export.KnowledgeScope{Courses: []string{"C2"}}); got != "course,lecture,note,transcript,note" {
		t.Fatal(got)
	}
	// Without transcripts, C1's lecture has nothing left to export.
	if got := keys(export.KnowledgeScope{SkipTranscripts: true}); got != "course,lecture,note,note" {
		t.Fatal(got)
	}
}

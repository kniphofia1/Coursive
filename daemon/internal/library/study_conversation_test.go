package library

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/canvasfiles"
)

func TestStudyConversationAmbientFocusRoundTrip(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	c, err := l.StudyConversation(ctx, "one", "drawer", nil)
	if err != nil {
		t.Fatal(err)
	}
	for _, kind := range []string{"card", "passage"} {
		focus := canvas.StudyFocusChip{ID: "focus", Kind: kind, ObjectID: "page", Label: "Worksheet", Anchor: &canvas.StudyAnchor{ID: "object-page", Kind: "pdf", ObjectID: "page", Page: 2}}
		c.Turns = append(c.Turns, canvas.StudyTurn{ID: kind, State: "done", AmbientFocus: &focus})
		if _, err = l.StudyConversation(ctx, "one", "drawer", &c); err != nil {
			t.Fatal(err)
		}
		c, err = l.StudyConversation(ctx, "one", "drawer", nil)
		if err != nil || !reflect.DeepEqual(c.Turns[len(c.Turns)-1].AmbientFocus, &focus) {
			t.Fatal("lost ambient focus", err)
		}
	}
	for _, focus := range []canvas.StudyFocusChip{
		{ID: "focus", Kind: "file", Path: "notes.md"},
		{ID: "focus", Kind: "region"},
		{ID: "focus", Kind: "lesson", ObjectID: "lesson"},
		{ID: "focus", Kind: "courseware", ObjectID: "lesson", Path: "slides.pdf"},
		{ID: "focus", Kind: "passage"},
	} {
		c.Turns[0].AmbientFocus = &focus
		if _, err = l.StudyConversation(ctx, "one", "drawer", &c); !errors.Is(err, canvas.ErrStudyInvalid) {
			t.Fatalf("accepted invalid ambient focus %+v: %v", focus, err)
		}
	}
}

func TestStudyConversationIsolationCASAndSplitHistory(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := context.Background()
	before, e := l.StudyCanvas(ctx, "one")
	if e != nil {
		t.Fatal(e)
	}
	before.Version = 2
	before, e = l.SaveStudyCanvas(ctx, "one", before)
	if e != nil {
		t.Fatal(e)
	}
	lec, _ := l.Store.Lecture(ctx, "one")
	board, e := os.OpenRoot(l.Abs(boardDir(t, l, lectureBoard(t, l, lec.ID))))
	if e != nil {
		t.Fatal(e)
	}
	defer board.Close()
	original, e := canvasfiles.Current(board)
	if e != nil {
		t.Fatal(e)
	}
	for _, id := range []string{"first", "second"} {
		c, e := l.StudyConversation(ctx, "one", id, nil)
		if e != nil {
			t.Fatal(e)
		}
		c.Draft = "only " + id
		c.Turns = []canvas.StudyTurn{{ID: "turn", Question: "question " + id, Answer: "answer", State: "done", ContextKey: id}}
		saved, e := l.StudyConversation(ctx, "one", id, &c)
		if e != nil || saved.Revision != 1 {
			t.Fatal(e, saved)
		}
		c.Revision = 0
		if _, e = l.StudyConversation(ctx, "one", id, &c); !errors.Is(e, canvas.ErrStudyConflict) {
			t.Fatal("stale chat overwrote history", e)
		}
	}
	first, e := l.StudyConversation(ctx, "one", "first", nil)
	if e != nil || first.Draft != "only first" {
		t.Fatal(e, first)
	}
	if _, e = l.StudyConversation(ctx, "one", "../escape", nil); e == nil {
		t.Fatal("accepted traversal")
	}
	before.Version = 3
	before.Objects = append(before.Objects, canvas.StudyObject{ID: "chat", Type: "conversation", ConversationID: "first", Layer: "main", W: 520, H: 620, Title: "AI"})
	if _, e = l.SaveStudyCanvas(ctx, "one", before); e != nil {
		t.Fatal(e)
	}
	backup, e := canvasfiles.Export(board, original.Heads[0])
	if e != nil || string(backup.Document) != string(original.Document) {
		t.Fatal("upgrade did not preserve original bytes", e)
	}
	reopened, e := l.StudyCanvas(ctx, "one")
	if e != nil || reopened.Objects[1].ConversationID != "first" {
		t.Fatal(e, reopened)
	}
}

func TestCourseMaterialScopeAndOriginalBytes(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := context.Background()
	lec, _ := l.Store.Lecture(ctx, "one")
	source := filepath.Join(l.Root, lec.Dir, "material.txt")
	if e := os.MkdirAll(filepath.Dir(source), 0700); e != nil {
		t.Fatal(e)
	}
	original := []byte("Original UTF-8 learning material")
	if e := os.WriteFile(source, original, 0600); e != nil {
		t.Fatal(e)
	}
	rel := filepath.ToSlash(filepath.Join(lec.Dir, "material.txt"))
	catalog, e := l.CourseCatalog(ctx, lec.CourseID)
	if e != nil {
		t.Fatal(e)
	}
	found := false
	for _, it := range catalog {
		if it.Path == rel {
			found = true
		}
		if it.CourseID != lec.CourseID {
			t.Fatal("cross-course leak")
		}
	}
	if !found {
		t.Fatal("missing material", lec)
	}
	out, e := l.ImportStudyMaterial(ctx, "one", rel)
	if e != nil {
		t.Fatal(e)
	}
	if out.Objects[0].Text != string(original) || out.Objects[0].SourceLectureID != "one" {
		t.Fatal(out)
	}
	b, _ := os.ReadFile(source)
	if string(b) != string(original) {
		t.Fatal("original modified")
	}
	for _, p := range []string{"../../secret.txt", "courses/not-in-course/material.txt"} {
		if _, e = l.ImportStudyMaterial(ctx, "one", p); e == nil {
			t.Fatal("accepted foreign reference")
		}
	}
}

func TestStudyContextIndependentTextSelections(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := context.Background()
	d, _ := l.StudyCanvas(ctx, "one")
	d.Objects = append(d.Objects, canvas.StudyObject{ID: "a", Type: "text", Layer: "main", W: 400, H: 300, Text: "one two"}, canvas.StudyObject{ID: "b", Type: "text", Layer: "main", W: 400, H: 300, Text: "three four"})
	d, e := l.SaveStudyCanvas(ctx, "one", d)
	if e != nil {
		t.Fatal(e)
	}
	out, e := l.StudyContext(ctx, "one", canvas.StudyContextRequest{Revision: d.Revision, Objects: []string{"a", "b"}, Selections: map[string]canvas.StudySelection{"a": {ObjectID: "a", Start: 4, End: 7}, "b": {ObjectID: "b", Start: 0, End: 5}}})
	if e != nil {
		t.Fatal(e)
	}
	if len(out.Sources) != 2 || out.Sources[0].Text != "two" || out.Sources[1].Text != "three" {
		t.Fatal(out)
	}
	for _, s := range out.Sources {
		if strings.Contains(s.ID, "lecture") {
			t.Fatal("unselected video was included")
		}
	}
}

func TestStudyConversationValidatesGroundedResults(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := context.Background()
	anchor := `{"id":"object-pdf","object_id":"pdf","kind":"pdf","page":2,"start":4,"end":12}`
	save := func(id, result string) error {
		c, e := l.StudyConversation(ctx, "one", id, nil)
		if e != nil {
			t.Fatal(e)
		}
		c.Turns = []canvas.StudyTurn{{ID: "turn", Question: "q", Answer: "a", State: "done", Result: json.RawMessage(result)}}
		_, e = l.StudyConversation(ctx, "one", id, &c)
		return e
	}
	good := `{"schema_version":2,"sources":[],"evidence":[{"id":"e1","source_id":"object-pdf","kind":"exact_text","status":"verified","label":"第 2 页","anchor":` + anchor + `}],"suggestions":[{"kind":"open_source","evidence_id":"e1"},{"kind":"ask_followup","text":"再举一个例子"}]}`
	if e := save("good", good); e != nil {
		t.Fatal("valid grounded result rejected", e)
	}
	if e := save("legacy", `{"sources":[{"anything":true}]}`); e != nil {
		t.Fatal("legacy result rejected", e)
	}
	fp := strings.Repeat("a", 64)
	course := func(source string) string {
		return `{"schema_version":2,"evidence":[{"id":"e1","source_id":"course-x","kind":"exact_text","status":"verified","anchor":{"id":"x","kind":"text","start":3,"end":9,"quote":"原文"},"course_source":` + source + `}]}`
	}
	if e := save("course", course(`{"id":"x","path":"a/b.md","offset_unit":"utf16","offset":3,"end":9,"fingerprint":"`+fp+`"}`)); e != nil {
		t.Fatal("course evidence rejected", e)
	}
	for name, source := range map[string]string{
		"course text kept":  `{"id":"x","path":"a/b.md","offset_unit":"utf16","offset":3,"end":5,"text":"原文","fingerprint":"` + fp + `"}`,
		"course escape":     `{"id":"x","path":"../b.md","offset_unit":"utf16","offset":3,"end":9,"fingerprint":"` + fp + `"}`,
		"course codepoints": `{"id":"x","path":"a/b.md","offset_unit":"rune","offset":3,"end":9,"fingerprint":"` + fp + `"}`,
	} {
		if e := save("bad", course(source)); !errors.Is(e, canvas.ErrStudyInvalid) {
			t.Fatal(name, "accepted", e)
		}
	}
	for name, result := range map[string]string{
		"unknown kind":      `{"schema_version":2,"evidence":[{"id":"e1","kind":"guess","status":"verified","anchor":` + anchor + `}]}`,
		"unknown status":    `{"schema_version":2,"evidence":[{"id":"e1","kind":"exact_text","status":"likely","anchor":` + anchor + `}]}`,
		"duplicate id":      `{"schema_version":2,"evidence":[{"id":"e1","kind":"exact_text","status":"verified","anchor":` + anchor + `},{"id":"e1","kind":"exact_text","status":"verified","anchor":` + anchor + `}]}`,
		"bad id":            `{"schema_version":2,"evidence":[{"id":"x1","kind":"exact_text","status":"verified","anchor":` + anchor + `}]}`,
		"bad anchor":        `{"schema_version":2,"evidence":[{"id":"e1","kind":"exact_text","status":"verified","anchor":{"id":"object-pdf","object_id":"pdf","kind":"pdf","start":9,"end":2}}]}`,
		"unissued jump":     `{"schema_version":2,"suggestions":[{"kind":"open_source","evidence_id":"e9"}]}`,
		"action suggestion": `{"schema_version":2,"suggestions":[{"kind":"delete_card","text":"x"}]}`,
		"too many":          `{"schema_version":2,"suggestions":[{"kind":"ask_followup","text":"a"},{"kind":"ask_followup","text":"b"},{"kind":"ask_followup","text":"c"}]}`,
		"future schema":     `{"schema_version":3}`,
	} {
		if e := save("bad", result); !errors.Is(e, canvas.ErrStudyInvalid) {
			t.Fatal(name, "accepted", e)
		}
	}
}

func TestConversationTreeContract(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	c := canvas.StudyConversation{ID: "tree", Version: 2, ActiveLeafID: "b",
		Turns:     []canvas.StudyTurn{{ID: "a", State: "done"}, {ID: "b", ParentID: "a", State: "done"}},
		Inactive:  []canvas.StudyTurn{{ID: "c", ParentID: "a", State: "done"}, {ID: "d", ParentID: "c", State: "done"}},
		TurnOrder: []string{"a", "b", "c", "d"}}
	if _, err := l.StudyConversation(ctx, "one", c.ID, &c); err != nil {
		t.Fatal(err)
	}
	stored, err := l.StudyConversation(ctx, "one", c.ID, nil)
	if err != nil || stored.ActiveLeafID != "b" || stored.Inactive[1].ParentID != "c" || stored.Turns[1].ParentID != "a" || !reflect.DeepEqual(stored.TurnOrder, c.TurnOrder) {
		t.Fatal("tree roundtrip", stored, err)
	}
	for name, mutate := range map[string]func(*canvas.StudyConversation){
		"wrong parent":   func(n *canvas.StudyConversation) { n.Turns[1].ParentID = "c" },
		"missing parent": func(n *canvas.StudyConversation) { n.Inactive[1].ParentID = "absent" },
		"wrong leaf":     func(n *canvas.StudyConversation) { n.ActiveLeafID = "c" },
		"duplicate":      func(n *canvas.StudyConversation) { n.Inactive[1].ID = "b" },
		"order limit":    func(n *canvas.StudyConversation) { n.TurnOrder = make([]string, 301) },
	} {
		t.Run(name, func(t *testing.T) {
			next, err := l.StudyConversation(ctx, "one", c.ID, nil)
			if err != nil {
				t.Fatal(err)
			}
			mutate(&next)
			if _, err = l.StudyConversation(ctx, "one", c.ID, &next); !errors.Is(err, canvas.ErrStudyInvalid) {
				t.Fatalf("got %v", err)
			}
		})
	}
	for i := 4; i < 300; i++ {
		id := fmt.Sprintf("turn%d", i)
		stored.Inactive = append(stored.Inactive, canvas.StudyTurn{ID: id, ParentID: "a", State: "done"})
		stored.TurnOrder = append(stored.TurnOrder, id)
	}
	if _, err = l.StudyConversation(ctx, "one", c.ID, &stored); err != nil {
		t.Fatal("rejected 300", err)
	}
	stored.Inactive = append(stored.Inactive, canvas.StudyTurn{ID: "extra", State: "done"})
	if _, err = l.StudyConversation(ctx, "one", c.ID, &stored); !errors.Is(err, canvas.ErrStudyInvalid) {
		t.Fatal("accepted 301", err)
	}
}

func TestConversationSwitchDeleteAndRestore(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	root := canvas.StudyTurn{ID: "base", State: "done", Answer: "旧内容"}
	a := canvas.StudyTurn{ID: "a", ParentID: root.ID, State: "done", Answer: "✎"}
	b := canvas.StudyTurn{ID: "b", ParentID: root.ID, State: "done", Answer: "另一种解法"}
	c := canvas.StudyConversation{ID: "tree", Version: 2}
	for i, step := range []struct {
		leaf  canvas.StudyTurn
		other []canvas.StudyTurn
		order []string
	}{
		{a, nil, []string{"base", "a"}},
		{b, []canvas.StudyTurn{a}, []string{"base", "a", "b"}},
		{a, []canvas.StudyTurn{b}, []string{"base", "a", "b"}},
		{a, nil, []string{"base", "a"}},
		{b, []canvas.StudyTurn{a}, []string{"base", "a", "b"}},
	} {
		prior := c
		c.ActiveLeafID = step.leaf.ID
		c.Turns = []canvas.StudyTurn{root, step.leaf}
		c.Inactive = step.other
		c.TurnOrder = step.order
		saved, err := l.StudyConversation(ctx, "one", c.ID, &c)
		if err != nil {
			t.Fatal(i, err)
		}
		if i > 0 {
			if _, err := l.StudyConversation(ctx, "one", c.ID, &prior); !errors.Is(err, canvas.ErrStudyConflict) {
				t.Fatal(i, "stale branch", err)
			}
		}
		c, err = l.StudyConversation(ctx, "one", c.ID, nil)
		if err != nil || c.Revision != saved.Revision || c.ActiveLeafID != step.leaf.ID || len(c.Turns) != 2 || c.Turns[1].Answer != step.leaf.Answer || c.Turns[1].ParentID != "base" || len(c.Inactive) != len(step.other) || !reflect.DeepEqual(c.TurnOrder, step.order) {
			t.Fatal(i, "lost branch", err, c)
		}
	}
}

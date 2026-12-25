package library

import (
	"bytes"
	"context"
	"errors"
	"os"
	"reflect"
	"slices"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
)

func TestCanvasMemoryFollowsTheCardsAndTravelsInPackages(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := context.Background()
	nb, err := l.CreateCanvas(ctx, "记忆", nil)
	if err != nil {
		t.Fatal(err)
	}
	raw := nb.ID
	d, err := l.NotebookCanvas(ctx, raw, nil)
	if err != nil {
		t.Fatal(err)
	}
	for _, id := range []string{"a", "b", "c"} {
		d.Objects = append(d.Objects, canvas.StudyObject{ID: id, Type: "text", Layer: d.Layers[0].ID, Title: "卡片 " + id, Text: id, W: 200, H: 100})
	}
	d.Connections = []canvas.StudyConnection{{ID: "ab", From: "a", To: "b"}}
	if d, err = l.NotebookCanvas(ctx, raw, &d); err != nil {
		t.Fatal(err)
	}
	summary, mastery, questions := "页表把虚拟页映射到物理页", "learning", []string{"多级页表为什么省空间？"}
	m, err := l.PatchCardMemory(ctx, nb.ID, "a", canvas.CardMemoryPatch{Summary: &summary, Mastery: &mastery, OpenQuestions: &questions})
	if err != nil || m.Revision != 1 || m.Cards["a"].Summary != summary || m.Cards["a"].UpdatedAt == 0 {
		t.Fatal(m, err)
	}
	if _, err = l.PatchCardMemory(ctx, nb.ID, "missing", canvas.CardMemoryPatch{Summary: &summary}); !errors.Is(err, os.ErrNotExist) {
		t.Fatal(err)
	}
	bad := "expert"
	if _, err = l.PatchCardMemory(ctx, nb.ID, "b", canvas.CardMemoryPatch{Mastery: &bad}); !errors.Is(err, canvas.ErrStudyInvalid) {
		t.Fatal(err)
	}
	m, err = l.CanvasMemory(ctx, nb.ID)
	if err != nil || len(m.Cards) != 1 || !reflect.DeepEqual(m.Clusters, []canvas.MemoryCluster{{Title: "卡片 a", CardIDs: []string{"a", "b"}}}) {
		t.Fatal(m, err)
	}

	var buf bytes.Buffer
	if _, err = l.ExportCanvasBundle(ctx, nb.ID, false, &buf); err != nil {
		t.Fatal(err)
	}
	other, _ := reviewFixture(t)
	got, err := other.ImportCanvasBundle(ctx, bytes.NewReader(buf.Bytes()), int64(buf.Len()))
	if err != nil {
		t.Fatal(err)
	}
	if imported, err := other.CanvasMemory(ctx, got.ID); err != nil || imported.Cards["a"].Summary != summary || imported.Revision != 0 {
		t.Fatal(imported, err)
	}

	d.Objects = slices.DeleteFunc(d.Objects, func(o canvas.StudyObject) bool { return o.ID == "a" })
	d.Connections = nil
	if d, err = l.NotebookCanvas(ctx, raw, &d); err != nil {
		t.Fatal(err)
	}
	if m, err = l.CanvasMemory(ctx, nb.ID); err != nil || len(m.Cards) != 0 || m.Clusters != nil {
		t.Fatal(m, err)
	}
	if _, err = l.PatchCardMemory(ctx, nb.ID, "b", canvas.CardMemoryPatch{Summary: &summary}); err != nil {
		t.Fatal(err)
	}
	empty := ""
	if m, err = l.PatchCardMemory(ctx, nb.ID, "b", canvas.CardMemoryPatch{Summary: &empty}); err != nil || len(m.Cards) != 0 {
		t.Fatal(m, err)
	}
}

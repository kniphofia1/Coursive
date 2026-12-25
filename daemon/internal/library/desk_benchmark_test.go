package library

import (
	"fmt"
	"path/filepath"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func BenchmarkStageDeskDraft(b *testing.B) {
	dir := b.TempDir()
	st, err := store.Open(filepath.Join(dir, "library.db"))
	if err != nil {
		b.Fatal(err)
	}
	defer st.Close()
	lib, err := Open(dir, st)
	if err != nil {
		b.Fatal(err)
	}
	n, err := lib.CreateNotebook(b.Context(), "notes", "")
	if err != nil {
		b.Fatal(err)
	}
	ctx := canvas.StandaloneContext(b.Context(), n.ID)
	d, err := lib.StudyCanvas(ctx, n.ID)
	if err != nil {
		b.Fatal(err)
	}
	x, y := 14., 54.
	proposal := canvas.DeskDraft{Base: d.BaseHash, Title: "outline", Operations: []canvas.DeskOperation{{Op: "add", ID: "outline", X: &x, Y: &y, Layer: "main", Title: "plan"}}}
	i := 0
	for b.Loop() {
		i++
		if _, err := lib.StageDeskDraft(ctx, n.ID, fmt.Sprintf("%032x", i), proposal); err != nil {
			b.Fatal(err)
		}
	}
}

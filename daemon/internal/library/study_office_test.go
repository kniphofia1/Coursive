package library

import (
	"bytes"
	"os"
	"testing"
)

func TestPlacedOfficeAndGenericOriginalSurviveCardRemoval(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	n, err := l.CreateNotebook(ctx, "materials", "")
	if err != nil {
		t.Fatal(err)
	}
	board := n.ID
	doc, err := l.NotebookCanvas(ctx, n.ID, nil)
	if err != nil {
		t.Fatal(err)
	}
	office, err := os.ReadFile("testdata/study-office/slides.pptx")
	if err != nil {
		t.Fatal(err)
	}
	files := map[string][]byte{"lecture.pptx": office, "attachment.bin": {0, 1, 255}}
	for name, data := range files {
		if _, err := l.UploadFolderMaterial(ctx, board, name, bytes.NewReader(data)); err != nil {
			t.Fatal(err)
		}
		place, err := l.PlaceFolderMaterial(ctx, board, name)
		if err != nil {
			t.Fatal(err)
		}
		c := place.Objects[0]
		if c.Type != "text" || (name == "lecture.pptx" && c.Generation != "office-original") || (name == "attachment.bin" && c.Generation != "file-original") {
			t.Fatalf("unexpected card %s", c.Generation)
		}
		doc.Objects = append(doc.Objects, c)
	}
	doc, err = l.NotebookCanvas(ctx, n.ID, &doc)
	if err != nil {
		t.Fatal(err)
	}
	cards := doc.Objects
	doc.Objects = nil
	if _, err := l.NotebookCanvas(ctx, n.ID, &doc); err != nil {
		t.Fatal(err)
	}
	for _, c := range cards {
		raw, err := os.ReadFile(l.Abs(l.Native.Snapshot().Personal().Dir() + "/" + c.Source))
		if err != nil || !bytes.Equal(raw, files[c.Title]) {
			t.Fatalf("original changed for %s: %v", c.Title, err)
		}
	}
}

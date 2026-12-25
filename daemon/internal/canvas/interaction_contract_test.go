package canvas

import (
	"encoding/json"
	"errors"
	"io"
	"os"
	"testing"
)

// Exercise the real save validator on synthetic Flutter snapshots. The
// producer creates a fresh file exclusively. No live library is required.
func TestInteractionSnapshots(t *testing.T) {
	path := os.Getenv("COURSIVE_CANVAS_CASES")
	if path == "" {
		t.Skip("set COURSIVE_CANVAS_CASES when running app/test/canvas_save_chaos_test.dart and this test")
	}
	file, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer file.Close()
	root, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	decoder := json.NewDecoder(file)
	count := 0
	for {
		var doc StudyDocument
		err := decoder.Decode(&doc)
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			t.Fatalf("snapshot %d: %v", count, err)
		}
		if len(doc.Objects) != 2 || len(doc.Strokes) != 2 || len(doc.Connections) != 1 {
			t.Fatalf("snapshot %d lost a card, stroke or link", count)
		}
		if err := ValidateStudy(doc, root, "fixture", true); err != nil {
			t.Fatalf("batch %d step %d: %v", count/16, count%16, err)
		}
		if count == 0 {
			// Negative controls keep this check sensitive to the original failures.
			doc.Strokes[0].Width = 250
			if ValidateStudy(doc, root, "fixture", true) == nil {
				t.Fatal("accepted an oversized stroke")
			}
			doc.Strokes[0].Width = 3
			doc.Strokes[0].Anchor = "missing"
			if ValidateStudy(doc, root, "fixture", true) == nil {
				t.Fatal("accepted an orphaned annotation")
			}
		}
		count++
	}
	if count != 24*16 {
		t.Fatalf("got %d snapshots, expected 384", count)
	}
	t.Logf("Validated %d standalone Flutter snapshots", count)
}

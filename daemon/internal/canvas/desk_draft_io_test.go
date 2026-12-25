package canvas

import (
	"errors"
	"os"
	"testing"
)

func TestDraftRejectsLinkedRecord(t *testing.T) {
	r, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()
	if err := r.MkdirAll("board/study-drafts", 0700); err != nil {
		t.Fatal(err)
	}
	const task = "10000000000000000000000000000001"
	sample := []byte(`{"id":"` + task + `","operations":[{"op":"add"}]}`)
	if err := r.WriteFile("board/study-drafts/other.json", sample, 0600); err != nil {
		t.Fatal(err)
	}
	if err := r.Symlink("other.json", "board/study-drafts/"+task+".json"); err != nil {
		t.Skip(err)
	}
	if _, err := ReadDeskDraft(r, "board", task); !errors.Is(err, ErrStudyInvalid) {
		t.Fatalf("linked record accepted: %v", err)
	}
}

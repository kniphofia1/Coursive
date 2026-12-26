package canvasfiles

import (
	"strings"
	"testing"
)

func TestReviewSyncDoesNotRewriteInk(t *testing.T) {
	a, b := openTestStore(t), openTestStore(t)
	body := `{"version":10,"layers":[{"id":"main"}],"strokes":[{"id":"a","points":[[1,2,0.8]]}],"ink_beautify":[{"id":"g","sourceStrokeIds":["a"],"fontFamily":"lxgw","blocks":[{"kind":"text","text":"swtch"}]}]}`
	original := saveTestStore(t, a, View{}, body)
	changed := strings.Replace(body, "lxgw", "caveat", 1)
	next := saveTestStore(t, a, original, changed)
	for k, v := range original.parts {
		if strings.HasPrefix(k, "ink/") && next.parts[k] != v {
			t.Fatal("font switch rewrote source samples")
		}
	}
	transfer(t, a, b, "")
	got, err := ReadAt(b, "")
	if err != nil {
		t.Fatal(err)
	}
	equalDocument(t, got.Document, []byte(changed))
}

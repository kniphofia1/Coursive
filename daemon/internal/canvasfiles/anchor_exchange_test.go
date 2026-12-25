package canvasfiles

import (
	"bytes"
	"testing"
)

func TestV9AnchorExchangePreservesExtensions(t *testing.T) {
	a, b := openTestStore(t), openTestStore(t)
	doc := []byte(`{"version":9,"layers":[],"objects":[{"id":"a","future":42,"anchor_links":[{"id":"e","source":{"card":"a","kind":"card"},"target":{"card":"b","kind":"card"},"relation":"expand","preview":"Note","later":[1]}]},{"id":"b","text":"old"}]}`)
	if _, e := SaveRevision(a, View{}, doc, 1); e != nil {
		t.Fatal(e)
	}
	transfer(t, a, b, "")
	v, e := ReadAt(b, "")
	if e != nil {
		t.Fatal(e)
	}
	edited := bytes.Replace(doc, []byte("old"), []byte("new"), 1)
	if _, e = SaveRevision(b, v, edited, 2); e != nil {
		t.Fatal(e)
	}
	transfer(t, b, a, "")
	v, e = ReadAt(a, "")
	if e != nil {
		t.Fatal(e)
	}
	equalDocument(t, v.Document, edited)
}

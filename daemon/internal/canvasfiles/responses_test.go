package canvasfiles

import (
	"bytes"
	"fmt"
	"os"
	"testing"
)

func TestCanvasCausalResponses(t *testing.T) {
	roots := []*os.Root{openTestStore(t), openTestStore(t), openTestStore(t)}
	doc := func(answers string) []byte {
		return fmt.Appendf(nil, `{"version":9,"layers":[],"future":{"kept":true},"objects":[{"id":"exercise","text":"Q","responses":%s,"future_card":5},{"id":"peer","text":"note"}],"connections":[{"id":"edge","from":"exercise","to":"peer"}]}`, answers)
	}
	base, e := SaveRevision(roots[0], View{}, doc(`{"clear":"old","same":"initial"}`), 1)
	if e != nil {
		t.Fatal(e)
	}
	for _, other := range roots[1:] {
		transfer(t, roots[0], other, "")
	}
	answers := []string{`{"a":"一","same":"first"}`, `{"b":"二","clear":"old","same":"second"}`, `{"c":"三","clear":"old","same":"initial"}`}
	var heads []string
	for i, r := range roots {
		v, e := SaveRevision(r, base, doc(answers[i]), int64(i+2))
		if e != nil {
			t.Fatal(e)
		}
		heads = append(heads, v.Heads[0])
	}
	// Delayed and repeated delivery must not affect the projection or add a revision.
	for _, pair := range [][2]int{{1, 0}, {2, 1}, {1, 0}, {0, 2}, {2, 1}, {0, 2}} {
		transfer(t, roots[pair[0]], roots[pair[1]], "")
	}
	var first View
	for _, r := range roots {
		v, e := ReadAt(r, "")
		if e != nil {
			t.Fatal(e)
		}
		if len(v.Heads) != 3 || v.Incomplete {
			t.Fatal(v.Heads)
		}
		equalDocument(t, v.Document, doc(`{"a":"一","b":"二","c":"三","same":"second"}`))
		if first.Token != "" && (!bytes.Equal(first.Document, v.Document) || first.Token != v.Token) {
			t.Fatal("unstable projection")
		}
		first = v
		for i, id := range heads {
			original, e := ReadAt(r, id)
			if e != nil {
				t.Fatal(e)
			}
			equalDocument(t, original.Document, doc(answers[i]))
		}
		again, e := Save(r, v, v.Document)
		if e != nil || again.Token != v.Token {
			t.Fatal("no-op save created a revision", e)
		}
	}
	// Reverting the projection to the winning physical blob is a real edit.
	edited, e := Save(roots[0], first, doc(answers[2]))
	if e != nil || edited.Token == first.Token {
		t.Fatal("ignored explicit clear", e)
	}
	equalDocument(t, edited.Document, doc(answers[2]))
}

func TestCanvasCausalResponsesAfterConcurrentRead(t *testing.T) {
	left, right := openTestStore(t), openTestStore(t)
	const empty = `{}`
	doc := func(answers string) []byte {
		return fmt.Appendf(nil, `{"version":9,"layers":[],"objects":[{"id":"exercise","text":"Q","responses":%s}],"connections":[]}`, answers)
	}
	base, e := SaveRevision(left, View{}, doc(empty), 1)
	if e != nil {
		t.Fatal(e)
	}
	transfer(t, left, right, "")
	if _, e = SaveRevision(left, base, doc(`{"a":"1"}`), 2); e != nil {
		t.Fatal(e)
	}
	if _, e = SaveRevision(right, base, doc(`{"b":"2"}`), 3); e != nil {
		t.Fatal(e)
	}
	transfer(t, left, right, "")
	transfer(t, right, left, "")
	common, e := ReadAt(left, "")
	if e != nil {
		t.Fatal(e)
	}
	equalDocument(t, common.Document, doc(`{"a":"1","b":"2"}`))
	// Both replicas saw a and b. Clearing both while another replica answers
	// c must not restore any, even though a and b have separate writers.
	if _, e = SaveRevision(left, common, doc(empty), 4); e != nil {
		t.Fatal(e)
	}
	if _, e = SaveRevision(right, common, doc(`{"a":"1","b":"2","c":"3"}`), 5); e != nil {
		t.Fatal(e)
	}
	transfer(t, left, right, "")
	transfer(t, right, left, "")
	var token string
	for _, root := range []*os.Root{left, right} {
		got, e := ReadAt(root, "")
		if e != nil || got.Incomplete || len(got.Heads) != 2 {
			t.Fatal("incomplete projection", e, got.Heads)
		}
		equalDocument(t, got.Document, doc(`{"c":"3"}`))
		if token != "" && got.Token != token {
			t.Fatal("replicas diverged")
		}
		token = got.Token
		same, err := Save(root, got, got.Document)
		if err != nil || same.Token != token {
			t.Fatal("spurious revision", err)
		}
	}
}

// A and B have seen an answer that C has never received. B saves a different
// key, A clears the shared answer, and C writes its own while still offline.
func TestCanvasCausalResponsesWithLaggingPeer(t *testing.T) {
	a, b, c := openTestStore(t), openTestStore(t), openTestStore(t)
	write := func(r *os.Root, answers string, clock int64) {
		v, err := ReadAt(r, "")
		if err != nil {
			t.Fatal(err)
		}
		doc := fmt.Appendf(nil, `{"version":9,"layers":[],"objects":[{"id":"q","text":"Q","responses":%s}],"connections":[]}`, answers)
		if _, err = SaveRevision(r, v, doc, clock); err != nil {
			t.Fatal(err)
		}
	}
	write(a, `{}`, 1)
	transfer(t, a, c, "")
	write(a, `{"a":"1"}`, 2)
	transfer(t, a, b, "")
	write(a, `{}`, 3)
	write(b, `{"a":"1","b":"2"}`, 4)
	write(c, `{"c":"3"}`, 5)
	transfer(t, b, a, "")
	transfer(t, c, a, "")
	transfer(t, a, c, "")
	transfer(t, a, b, "")
	for _, root := range []*os.Root{a, b, c} {
		v, err := ReadAt(root, "")
		if err != nil || v.Incomplete || len(v.Heads) != 3 {
			t.Fatal("incomplete", err, v.Heads)
		}
		equalDocument(t, v.Document, []byte(`{"version":9,"layers":[],"objects":[{"id":"q","text":"Q","responses":{"b":"2","c":"3"}}],"connections":[]}`))
		again, err := Save(root, v, v.Document)
		if err != nil || again.Token != v.Token {
			t.Fatal("spurious revision", err)
		}
	}
}

// A note-only save can fork the history before either peer edits the quiz.
// A later answer to "other" must not advance the clock of "same".
func TestCanvasCausalResponsesIndependentClocks(t *testing.T) {
	a, b := openTestStore(t), openTestStore(t)
	doc := func(answers string, note string) []byte {
		return fmt.Appendf(nil, `{"version":9,"layers":[],"objects":[{"id":"q","text":"Q","responses":%s},{"id":"note","text":%q}],"connections":[]}`, answers, note)
	}
	write := func(r *os.Root, answers string, note string, when int64) {
		base, e := ReadAt(r, "")
		if e != nil {
			t.Fatal(e)
		}
		if _, e = SaveRevision(r, base, doc(answers, note), when); e != nil {
			t.Fatal(e)
		}
	}
	write(a, `{}`, "base", 1)
	transfer(t, a, b, "")
	write(a, `{}`, "left", 2)
	write(b, `{}`, "right", 3)
	write(a, `{"same":"left","a":""}`, "left", 4)
	write(b, `{"same":"right","b":"B"}`, "right", 5)
	write(a, `{"same":"left","a":"","other":"X"}`, "left", 6)
	transfer(t, a, b, "")
	transfer(t, b, a, "")
	for _, root := range []*os.Root{a, b} {
		got, e := ReadAt(root, "")
		if e != nil || got.Incomplete {
			t.Fatal(e)
		}
		equalDocument(t, got.Document, doc(`{"same":"right","a":"","b":"B","other":"X"}`, "right"))
	}
}

// Two peers move a card but agree on all answers. Its old snapshot may still
// be in transit. We can safely display and save their complete current state.
func TestCanvasCausalResponsesAgreedTips(t *testing.T) {
	a, b := openTestStore(t), openTestStore(t)
	doc := func(x int) []byte {
		return fmt.Appendf(nil, `{"version":9,"layers":[],"objects":[{"id":"q","text":"Q","x":%d,"responses":{"q":"yes"}}],"connections":[]}`, x)
	}
	base, err := SaveRevision(a, View{}, doc(0), 1)
	if err != nil {
		t.Fatal(err)
	}
	transfer(t, a, b, "")
	if _, err = SaveRevision(a, base, doc(3), 2); err != nil {
		t.Fatal(err)
	}
	if _, err = SaveRevision(b, base, doc(5), 3); err != nil {
		t.Fatal(err)
	}
	transfer(t, b, a, "")
	key := "cards/" + digest([]byte("q"))
	if err := a.Remove(blobPath(key, base.parts[key])); err != nil {
		t.Fatal(err)
	}
	got, err := ReadAt(a, "")
	if err != nil || got.Incomplete {
		t.Fatal("ignored complete tips", err)
	}
	equalDocument(t, got.Document, doc(5))
	if same, err := Save(a, got, got.Document); err != nil || same.Token != got.Token {
		t.Fatal("unnecessary revision", err)
	}
}

func TestCanvasCausalResponsesOmittedByMovingPeer(t *testing.T) {
	a, b := openTestStore(t), openTestStore(t)
	doc := func(x int, answers string) []byte {
		return fmt.Appendf(nil, `{"version":9,"layers":[],"objects":[{"id":"q","text":"Q","x":%d%s}],"connections":[]}`, x, answers)
	}
	const answer = `,"responses":{"q":"yes"}`
	base, err := SaveRevision(a, View{}, doc(0, ""), 1)
	if err != nil {
		t.Fatal(err)
	}
	transfer(t, a, b, "")
	if _, err = SaveRevision(a, base, doc(0, answer), 2); err != nil {
		t.Fatal(err)
	}
	if _, err = SaveRevision(b, base, doc(7, ""), 3); err != nil {
		t.Fatal(err)
	}
	transfer(t, b, a, "")
	got, err := ReadAt(a, "")
	if err != nil || got.Incomplete {
		t.Fatal("read concurrent edits", err)
	}
	equalDocument(t, got.Document, doc(7, answer))
}

func TestWidgetFormatChangeDoesNotAdoptConcurrentState(t *testing.T) {
	a, b := openTestStore(t), openTestStore(t)
	doc := func(format, responses string) []byte {
		return fmt.Appendf(nil, `{"version":9,"layers":[],"objects":[{"id":"diagram","type":"widget","format":"%s","text":"<svg/>","responses":%s}]}`, format, responses)
	}
	base, err := SaveRevision(a, View{}, doc("html", "{}"), 1)
	if err != nil {
		t.Fatal(err)
	}
	transfer(t, a, b, "")
	if _, err = SaveRevision(a, base, doc("html", `{"widget_state":"{}"}`), 2); err != nil {
		t.Fatal(err)
	}
	svg := doc("svg", "{}")
	if _, err = SaveRevision(b, base, svg, 3); err != nil {
		t.Fatal(err)
	}
	transfer(t, a, b, "")
	got, err := ReadAt(b, "")
	if err != nil {
		t.Fatal(err)
	}
	equalDocument(t, got.Document, svg)
}

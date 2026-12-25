package canvasfiles

import (
	"bytes"
	"errors"
	"os"
	"reflect"
	"strings"
	"testing"
)

func TestRepackPreservesConcurrentHeadsAndDrafts(t *testing.T) {
	a, b := openTestStore(t), openTestStore(t)
	save := func(root *os.Root, base View, data string, ms int64) View {
		v, err := SaveRevision(root, base, []byte(data), ms)
		if err != nil {
			t.Fatal(err)
		}
		return v
	}
	base := save(a, View{}, fixture, 10)
	transfer(t, a, b, "")
	left := save(a, base, strings.Replace(fixture, "original", "left draft", 1), 20)
	right := save(b, base, strings.Replace(fixture, "original", "right draft", 1), 20)
	transfer(t, b, a, "")
	transfer(t, a, b, "")
	first, second := openTestStore(t), openTestStore(t)
	translate := func(key string, data []byte) ([]byte, error) {
		if strings.HasPrefix(key, "bodies/") {
			data = bytes.ReplaceAll(data, []byte("draft"), []byte("saved"))
		}
		return data, nil
	}
	m, err := Repack(t.Context(), a, first, translate)
	if err != nil {
		t.Fatal(err)
	}
	n, err := Repack(t.Context(), b, second, translate)
	if err != nil || !reflect.DeepEqual(m, n) || len(m) != 3 {
		t.Fatalf("divergent history: %v %v %v", m, n, err)
	}
	for _, id := range []string{"", base.Heads[0], left.Heads[0], right.Heads[0]} {
		old, e := ReadAt(a, id)
		if e != nil {
			t.Fatal(e)
		}
		got, e := ReadAt(first, m[id])
		if e != nil || len(got.Heads) != len(old.Heads) {
			t.Fatal("lost branch", id, e)
		}
		equalDocument(t, bytes.ReplaceAll(old.Document, []byte("draft"), []byte("saved")), got.Document)
	}
	nodes, _, err := history(first)
	if err != nil || nodes[0].UpdatedAt != 10 || nodes[1].UpdatedAt != 20 || nodes[2].UpdatedAt != 20 {
		t.Fatal("clock changed", err)
	}
	// A missing historical body must fail even if neither tip still uses it.
	key := "bodies/" + digest([]byte("a"))
	if err = a.Remove(blobPath(key, digest([]byte("original")))); err != nil {
		t.Fatal(err)
	}
	if _, err = Repack(t.Context(), a, openTestStore(t), translate); !errors.Is(err, ErrIncomplete) {
		t.Fatal(err)
	}
}

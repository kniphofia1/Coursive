package datasync

import (
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"os"
	"strings"
	"testing"
)

func TestMergeRejectsTrailingRecordData(t *testing.T) {
	for _, s := range []string{`{"id":"a"}{"id":"b"}`, `{"id":"a"} trailing`} {
		if _, ok := mergeIdentified([][]json.RawMessage{{json.RawMessage(s)}}); ok {
			t.Fatalf("discarded suffix of %s", s)
		}
	}
}
func TestMergeRequiresConsistentQuizDefinitions(t *testing.T) {
	root, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	f := &folderStorage{&LocalFolder{root}}
	add := func(id, quiz string) Entry {
		raw := fmt.Sprintf(`{"quiz":%s,"attempts":[{"id":%q}]}`, quiz, id)
		h := fmt.Sprintf("%x", sha256.Sum256([]byte(raw)))
		if err := f.put(t.Context(), "objects/"+h, strings.NewReader(raw)); err != nil {
			t.Fatal(err)
		}
		return Entry{Hash: h, Size: int64(len(raw))}
	}
	for _, c := range []struct {
		a, b  string
		merge bool
	}{
		{"null", "null", false},
		{`{"n":9007199254740992}`, `{"n":9007199254740993}`, false},
		{`{"n":1,"best":1}`, `{"best":2,"n":1}`, true},
	} {
		a, b := add("a", c.a), add("b", c.b)
		key := "library/" + testSpace + "quizzes/q.json"
		entries := map[string]folderEntry{key: {Entry: a, Frontier: []operation{{Entry: a}, {Entry: b}}}}
		missing := map[string]error{}
		if err := (&Service{}).mergeFolderRecords(t.Context(), f, entries, missing); err != nil || len(missing) > 0 {
			t.Fatal(err, missing)
		}
		if (entries[key].Hash != a.Hash) != c.merge {
			t.Errorf("incorrect merge for %s and %s", c.a, c.b)
		}
	}
}

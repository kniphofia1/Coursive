package canvasfiles

import (
	"bytes"
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

const fixture = `{"version":8,"revision":3,"layers":[{"id":"main"}],"future":{"preserve":true},"objects":[{"id":"a","type":"text","text":"original","references":[3]},{"id":"b","type":"text","text":"independent"}],"strokes":[{"id":"stroke/一","points":[[2,4,0.33]]}],"plugin_objects":[]}`

func openTestStore(t *testing.T) *os.Root {
	t.Helper()
	r, e := os.OpenRoot(t.TempDir())
	if e != nil {
		t.Fatal(e)
	}
	t.Cleanup(func() { r.Close() })
	return r
}
func transfer(t *testing.T, from, to *os.Root, omit string) {
	t.Helper()
	err := fs.WalkDir(from.FS(), ".", func(name string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() {
			return to.MkdirAll(name, 0700)
		}
		if omit != "" && strings.Contains(name, omit) {
			return nil
		}
		data, err := from.ReadFile(name)
		if err != nil {
			return err
		}
		if old, e := to.ReadFile(name); e == nil && !bytes.Equal(old, data) {
			t.Fatalf("mutable file %s", name)
		}
		return to.WriteFile(name, data, 0600)
	})
	if err != nil {
		t.Fatal(err)
	}
}
func saveTestStore(t *testing.T, r *os.Root, v View, body string) View {
	t.Helper()
	got, e := Save(r, v, []byte(body))
	if e != nil {
		t.Fatal(e)
	}
	return got
}
func equalDocument(t *testing.T, a, b []byte) {
	t.Helper()
	var x, y any
	if json.Unmarshal(a, &x) != nil || json.Unmarshal(b, &y) != nil || !reflect.DeepEqual(x, y) {
		t.Fatalf("different documents:\n%s\n%s", a, b)
	}
}
func TestMergeOfflineCanvasesAndRecoverEachHead(t *testing.T) {
	a, b := openTestStore(t), openTestStore(t)
	initial := saveTestStore(t, a, View{}, fixture)
	equalDocument(t, initial.Document, []byte(fixture))
	transfer(t, a, b, "")
	left := saveTestStore(t, a, initial, strings.Replace(fixture, "original", "手改甲", 1))
	right := saveTestStore(t, b, initial, strings.Replace(fixture, "independent", "手改乙", 1))
	transfer(t, a, b, "")
	transfer(t, b, a, "")
	merged, err := ReadAt(a, "")
	if err != nil || len(merged.Heads) != 2 || merged.Incomplete {
		t.Fatal(merged, err)
	}
	want := strings.NewReplacer("original", "手改甲", "independent", "手改乙").Replace(fixture)
	equalDocument(t, merged.Document, []byte(want))
	for _, old := range []View{initial, left, right} {
		v, e := ReadAt(a, old.Heads[0])
		if e != nil {
			t.Fatal(e)
		}
		equalDocument(t, v.Document, old.Document)
	}
	if _, e := Save(a, left, left.Document); !errors.Is(e, ErrConflict) {
		t.Fatal("stale overwrite", e)
	}
	again := saveTestStore(t, a, merged, want)
	if again.Token != merged.Token {
		t.Fatal("retry created a revision")
	}
}

func TestPartialTransferAndSameCardRecovery(t *testing.T) {
	a, b := openTestStore(t), openTestStore(t)
	base := saveTestStore(t, a, View{}, fixture)
	transfer(t, a, b, "")
	first := saveTestStore(t, a, base, strings.Replace(fixture, "original", "changed A", 1))
	transfer(t, a, b, "bodies/")
	incomplete, e := ReadAt(b, "")
	if e != nil || !incomplete.Incomplete || incomplete.Token != base.Token {
		t.Fatal(incomplete, e)
	}
	if _, e := Save(b, incomplete, []byte(fixture)); !errors.Is(e, ErrIncomplete) {
		t.Fatal(e)
	}
	c := openTestStore(t)
	// Build a fresh second device from the original revision alone.
	otherBase := saveTestStore(t, c, View{}, fixture)
	second := saveTestStore(t, c, otherBase, strings.Replace(fixture, "original", "changed B", 1))
	transfer(t, c, b, "")
	transfer(t, a, b, "")
	v, e := ReadAt(b, "")
	if e != nil || v.Incomplete || len(v.Heads) != 2 {
		t.Fatal(v, e)
	}
	for _, branch := range []View{first, second} {
		old, e := ReadAt(b, branch.Heads[0])
		if e != nil {
			t.Fatal(e)
		}
		equalDocument(t, old.Document, branch.Document)
	}
}

func TestMovingOneCardPublishesNoInkOrBodies(t *testing.T) {
	r := openTestStore(t)
	base := saveTestStore(t, r, View{}, fixture)
	next := saveTestStore(t, r, base, strings.Replace(fixture, `"type":"text"`, `"type":"text","x":25`, 1))
	raw, e := os.ReadFile(filepath.Join(r.Name(), "changes", next.Heads[0]+".json"))
	if e != nil {
		t.Fatal(e)
	}
	var c change
	if json.Unmarshal(raw, &c) != nil || len(c.Parts) != 1 {
		t.Fatal(string(raw))
	}
	for k := range c.Parts {
		if !strings.HasPrefix(k, "cards/") {
			t.Fatal(k)
		}
	}
}

func TestConcurrentDeleteAndStrokeEditsMergeByEntity(t *testing.T) {
	a, b := openTestStore(t), openTestStore(t)
	initial := strings.Replace(fixture, `"points":[[2,4,0.33]]}`, `"points":[[2,4,0.33]]},{"id":"second","points":[[3,3,0.5]]}`, 1)
	base := saveTestStore(t, a, View{}, initial)
	transfer(t, a, b, "")
	left := strings.Replace(initial, `{"id":"a","type":"text","text":"original","references":[3]},`, "", 1)
	left = strings.Replace(left, "2,4,0.33", "4,4,0.33", 1)
	right := strings.NewReplacer("independent", "edited independently", "3,3,0.5", "6,6,0.5").Replace(initial)
	saveTestStore(t, a, base, left)
	saveTestStore(t, b, base, right)
	transfer(t, a, b, "")
	v, e := ReadAt(b, "")
	if e != nil {
		t.Fatal(e)
	}
	want := strings.NewReplacer("independent", "edited independently", "3,3,0.5", "6,6,0.5").Replace(left)
	equalDocument(t, v.Document, []byte(want))
}

func TestCanvasWaitsForFirstRevisionParts(t *testing.T) {
	source, target := openTestStore(t), openTestStore(t)
	original, err := SaveCurrent(source, "", []byte(fixture))
	if err != nil {
		t.Fatal(err)
	}
	if err = target.Mkdir(Directory, 0700); err != nil {
		t.Fatal(err)
	}
	transfer(t, source, target, "cards/")
	if _, err = Current(target); !errors.Is(err, ErrIncomplete) {
		t.Fatal(err)
	}
	if _, err = SaveCurrent(target, "", []byte(fixture)); !errors.Is(err, ErrIncomplete) {
		t.Fatal(err)
	}
	transfer(t, source, target, "")
	view, err := Current(target)
	if err != nil || view.Incomplete || view.Token != original.Token {
		t.Fatal(view, err)
	}
}

func TestCanvasCausalFrontierIgnoresHeightAndClockSkew(t *testing.T) {
	// Stamp each synthetic save explicitly, keeping all addresses content-based.
	stamp := func(root *os.Root, view View, ms int64) View {
		t.Helper()
		old := "changes/" + view.Heads[0] + ".json"
		b, err := root.ReadFile(old)
		if err != nil {
			t.Fatal(err)
		}
		var op change
		if err = json.Unmarshal(b, &op); err != nil {
			t.Fatal(err)
		}
		op.UpdatedAt = ms
		b, err = json.Marshal(op)
		if err != nil {
			t.Fatal(err)
		}
		if err = publish(root, "changes/"+digest(b)+".json", b); err != nil {
			t.Fatal(err)
		}
		if err = root.Remove(old); err != nil {
			t.Fatal(err)
		}
		next, err := ReadAt(root, "")
		if err != nil {
			t.Fatal(err)
		}
		return next
	}
	a, b := openTestStore(t), openTestStore(t)
	initial := stamp(a, saveTestStore(t, a, View{}, fixture), 0)
	transfer(t, a, b, "")
	left := strings.Replace(fixture, "original", "older edit", 1)
	first := stamp(a, saveTestStore(t, a, initial, left), 5000)
	// A descendant with an earlier timestamp supersedes its future-dated parent.
	left = strings.NewReplacer("older edit", "descendant", "independent", "other changed").Replace(left)
	tall := stamp(a, saveTestStore(t, a, first, left), 1000)
	if !strings.Contains(string(tall.Document), "descendant") {
		t.Fatal("ancestor won")
	}
	right := strings.Replace(fixture, `{"id":"a","type":"text","text":"original","references":[3]},`, "", 1)
	stamp(b, saveTestStore(t, b, initial, right), 2000)
	transfer(t, a, b, "")
	transfer(t, b, a, "")
	for _, root := range []*os.Root{a, b} {
		v, err := ReadAt(root, "")
		if err != nil {
			t.Fatal(err)
		}
		equalDocument(t, v.Document, []byte(strings.Replace(right, "independent", "other changed", 1)))
	}
}

func TestCanvasCausalCardPublicationFailureKeepsPriorHead(t *testing.T) {
	for _, dir := range []string{"cards", "bodies", "ink", "order"} {
		t.Run(dir, func(t *testing.T) {
			root := openTestStore(t)
			base := saveTestStore(t, root, View{}, fixture)
			next := strings.Replace(fixture, "original", "replacement", 1)
			next = strings.Replace(next, "stroke/一", "stroke/二", 1)
			s, err := encode([]byte(next), base, false)
			if err != nil {
				t.Fatal(err)
			}
			key := "cards/" + digest([]byte("a"))
			name := blobPath(key, s.parts[key])
			switch dir {
			case "bodies":
				name = blobPath("bodies/"+digest([]byte("a")), digest([]byte("replacement")))
			case "ink":
				key = "ink/" + digest([]byte("stroke/二"))
				name = blobPath(key, s.parts[key])
			case "order":
				name = blobPath("orders/ink", s.parts["orders/ink"])
			}
			if err := root.MkdirAll(filepath.Dir(name), 0700); err != nil {
				t.Fatal(err)
			}
			if err := root.WriteFile(name, []byte("collision"), 0600); err != nil {
				t.Fatal(err)
			}
			if _, err = Save(root, base, []byte(next)); !errors.Is(err, ErrConflict) {
				t.Fatalf("expected conflict, got %v", err)
			}
			v, err := ReadAt(root, "")
			if err != nil || v.Token != base.Token || v.Incomplete {
				t.Fatalf("published incomplete head: %v, %v", v.Heads, err)
			}
			equalDocument(t, v.Document, base.Document)
			if err := root.Remove(name); err != nil {
				t.Fatal(err)
			}
			retry := saveTestStore(t, root, base, next)
			equalDocument(t, retry.Document, []byte(next))
		})
	}
}

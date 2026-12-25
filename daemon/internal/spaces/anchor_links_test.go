package spaces

import (
	"errors"
	"github.com/walkerkiller/coursive/daemon/internal/canvasfiles"
	"os"
	"testing"
)

func TestResolveAnchorLinksAcrossSpaces(t *testing.T) {
	root, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	g := Graph{Spaces: map[string]Space{}, Canvases: map[string]Canvas{}}
	for _, id := range []string{"alpha", "beta"} {
		s := Space{ID: id, Key: id}
		g.Spaces[id] = s
		c := Canvas{ID: id, SpaceID: s.ID, Key: id}
		g.Canvases[id] = c
		if err = root.MkdirAll(c.Dir(s), 0700); err != nil {
			t.Fatal(err)
		}
		b, err := root.OpenRoot(c.Dir(s))
		if err != nil {
			t.Fatal(err)
		}
		_, err = canvasfiles.SaveCurrent(b, "", []byte(`{"version":9,"layers":[],"objects":[{"id":"shared","term_scope":"`+id+`","term_slug":"生词"}]}`))
		b.Close()
		if err != nil {
			t.Fatal(err)
		}
	}
	for _, uri := range []string{"coursive://term/beta/生词", "coursive-app://card/shared?canvas_id=beta"} {
		d, e := g.Resolve(root, uri)
		if e != nil || d.CanvasID != "beta" || d.ObjectID != "shared" || d.Kind != "canvas" {
			t.Fatal(uri, d, e)
		}
	}
	if _, e := g.Resolve(root, "coursive://card/shared"); !errors.Is(e, ErrGraph) {
		t.Fatal("ambiguous card", e)
	}
	for _, bad := range []string{"coursive://term/beta", "coursive://term/beta/a/b", "coursive://card/%2F"} {
		if _, e := g.Resolve(root, bad); e == nil {
			t.Fatal(bad)
		}
	}
}

func TestUpgradeRepairsAndAnchorHostsShareOneCodec(t *testing.T) {
	codec := LinkCodec{Aliases: map[string]string{
		"lecture/L":     "coursive://material/m",
		"notebook/gone": "coursive://space/s",
	}}
	text := "coursive://lecture/L?t=1.125&end=oops coursive://notebook/gone/lost coursive://note/n " +
		"coursive://card/c?canvas_id=b&page=0 coursive://term/b/t coursive://quiz/q?q=1"
	want := "coursive://material/m?start_ms=1125 coursive://space/s coursive://note/n " +
		"coursive://card/c?canvas_id=b coursive://term/b/t coursive://quiz/q?q=1"
	if got, err := codec.Rewrite(text); err != nil || got != want {
		t.Fatalf("mixed upgrade links: %q, %v", got, err)
	}
	if bad := codec.Unresolved(text + " coursive://asset/x."); len(bad) != 1 || bad[0] != "coursive://asset/x" {
		t.Fatal("unknown legacy link skipped by repair scan", bad)
	}
}

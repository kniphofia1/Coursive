package spaces

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path"
	"sync"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

func TestNewConversationRequiresBothFiles(t *testing.T) {
	for _, file := range []string{"conversation.json", "tree.json"} {
		t.Run(file, func(t *testing.T) {
			root, err := os.OpenRoot(t.TempDir())
			if err != nil {
				t.Fatal(err)
			}
			defer root.Close()
			c, err := Initialize(root)
			if err != nil {
				t.Fatal(err)
			}
			g := c.Snapshot()
			board := g.Format.NewCanvas(g.Personal(), "board", "Board")
			if err := c.PublishCanvas(root, board, ""); err != nil {
				t.Fatal(err)
			}
			conv, dir, err := c.Snapshot().Conversation(board.ID, "thread")
			if err != nil {
				t.Fatal(err)
			}
			key := conv.Key(g.Format)
			collision := path.Dir(dir) + "/.chat-" + key + "/" + file
			if err := root.MkdirAll(collision, 0700); err != nil {
				t.Fatal(err)
			}
			if err := c.WriteTree(root, conv, []byte(`{"text":"first"}`)); err == nil {
				t.Fatal("expected staging error")
			}
			if _, err := root.Lstat(dir); !errors.Is(err, fs.ErrNotExist) || len(c.Snapshot().Conversations) != 0 {
				t.Fatal("partially published conversation", err)
			}
			if err := root.Remove(collision); err != nil {
				t.Fatal(err)
			}
			const retry = `{"text":"retry"}`
			if err := c.WriteTree(root, conv, []byte(retry)); err != nil {
				t.Fatal(err)
			}
			reopened, err := Open(root)
			if err != nil || reopened.Conversations[key] != conv {
				t.Fatal("conversation not recoverable", err)
			}
			if got, err := root.ReadFile(dir + "/tree.json"); err != nil || string(got) != retry {
				t.Fatalf("stale reply after retry: %s %v", got, err)
			}
		})
	}
}

func TestSharedMaterials(t *testing.T) {
	root, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	c, err := Initialize(root)
	if err != nil {
		t.Fatal(err)
	}
	original := c.Snapshot()
	s := original.Personal()
	other, err := c.AddSpace(root, original.Format.NewSpace("other", "Other"))
	if err != nil {
		t.Fatal(err)
	}
	for _, id := range []string{"a:one", "b/two", "other"} {
		owner := s
		if id == "other" {
			owner = other
		}
		b := original.Format.NewCanvas(owner, id, "Board")
		if err = c.PublishCanvas(root, b, ""); err != nil {
			t.Fatal(err)
		}
	}
	dir, err := vault.Directory(root, s.Dir()+"/.incoming", true)
	if err != nil {
		t.Fatal(err)
	}
	defer dir.Close()
	stage := func(name string) string {
		if err := vault.Publish(dir, name, []byte("same immutable bytes")); err != nil {
			t.Fatal(err)
		}
		return s.Dir() + "/.incoming/" + name
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if _, e := c.AdoptMaterial(ctx, root, s.ID, stage("cancel"), "file.mp4", ""); !errors.Is(e, context.Canceled) {
		t.Fatal(e)
	}
	if _, e := c.AdoptMaterial(t.Context(), root, s.ID, stage("bad"), "file.mp4", "wrong"); !errors.Is(e, ErrChanged) {
		t.Fatal(e)
	}
	const n = 12
	var wg sync.WaitGroup
	var results [n]Material
	for i := range n {
		name := fmt.Sprintf("%d.mp4", i)
		from := stage(name)
		wg.Go(func() {
			m, e := c.AdoptMaterial(t.Context(), root, s.ID, from, name, "")
			if e != nil {
				t.Error(e)
			}
			results[i] = m
		})
	}
	wg.Wait()
	if len(original.Canvases) != 0 || len(original.Materials) != 0 {
		t.Fatal("snapshot mutated")
	}
	g, err := Open(root)
	if err != nil {
		t.Fatal(err)
	}
	if len(g.Materials) != 1 {
		t.Fatal("duplicate entries", len(g.Materials))
	}
	for _, result := range results {
		if result != results[0] {
			t.Fatal("split identity")
		}
	}
	m := results[0]
	var first fs.FileInfo
	for _, id := range []string{"a:one", "b/two"} {
		file, err := g.OpenMaterial(root, id, m.Path)
		if err != nil {
			t.Fatal(err)
		}
		info, err := file.Stat()
		file.Close()
		if err != nil {
			t.Fatal(err)
		}
		if first != nil && !os.SameFile(first, info) {
			t.Fatal("file copied")
		}
		first = info
	}
	if _, err = g.OpenMaterial(root, "other", m.Path); !errors.Is(err, fs.ErrNotExist) {
		t.Fatal(err)
	}
	if _, err = g.OpenMaterial(root, "a:one", "materials/../../device.db"); !errors.Is(err, fs.ErrNotExist) {
		t.Fatal(err)
	}
}

func TestLibraryGuideExamplesAndRealLink(t *testing.T) {
	codec := LinkCodec{Aliases: map[string]string{"lecture/L": "coursive://canvas/board"}}
	const prefix = "`coursive://courseware/<id>?file=<path>` and "
	got, e := codec.Rewrite(prefix + "[lesson](coursive://lecture/L?t=2).")
	if e != nil || got != prefix+"[lesson](coursive://canvas/board?start_ms=2000)." {
		t.Fatal(got, e)
	}
	checked := 0
	if err := codec.Check(got, func(host, id, obj string) bool { checked++; return host == "canvas" && id == "board" && obj == "" }); err != nil || checked != 1 {
		t.Fatal(err, checked)
	}
	const scheme = "notes use the coursive://. scheme, or coursive://!"
	if got, err := codec.Rewrite(scheme); err != nil || got != scheme || codec.Unresolved(scheme) != nil {
		t.Fatal("bare scheme read as a link", got, err)
	}
	for _, uri := range []string{"coursive://courseware/", "coursive://courseware/missing?file=x", "coursive://lecture/gone"} {
		if _, err := codec.Rewrite(prefix + uri); err == nil {
			t.Fatal("ignored real URI", uri)
		}
	}
}

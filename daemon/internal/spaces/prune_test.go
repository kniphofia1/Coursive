package spaces

import (
	"os"
	"testing"
)

func TestColdOpenPrunesOnlyEmptyShells(t *testing.T) {
	r, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()
	c, err := Initialize(r)
	if err != nil {
		t.Fatal(err)
	}
	space := c.Snapshot().Personal().Dir()
	for _, dir := range []string{"spaces/orphan", space + "/canvases/orphan", space + "/conversations/orphan"} {
		f := dir + "/sub/.hidden"
		if err := r.MkdirAll(dir+"/sub", 0700); err != nil {
			t.Fatal(err)
		}
		if err := r.WriteFile(f, nil, 0600); err != nil {
			t.Fatal(err)
		}
		if _, err := Open(r); err == nil {
			t.Fatal("accepted damaged graph", dir)
		}
		if err := r.Remove(f); err != nil {
			t.Fatal(err)
		}
		if _, err := Open(r); err != nil {
			t.Fatal(err)
		}
		if _, err := r.Stat(dir); !os.IsNotExist(err) {
			t.Fatal("shell remains", dir)
		}
	}
}

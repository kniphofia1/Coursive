package datasync

import (
	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"os"
	"path/filepath"
	"testing"
)

const testLineage = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const testSpace = "spaces/个人空间-0f32fd943036/"
const testContent = testSpace + "materials/"
const testBoard = testSpace + "canvases/Reader-22d5b7482c56"

func initSpace(t *testing.T, root string) {
	t.Helper()
	d, e := os.OpenRoot(root)
	if e != nil {
		t.Fatal(e)
	}
	defer d.Close()
	c, e := spaces.InitializeWithID(d, testLineage)
	if e != nil {
		t.Fatal(e)
	}
	if c.Snapshot().Personal().Dir()+"/" != testSpace {
		t.Fatal("fixture identity")
	}
}
func writeTestBoard(t *testing.T, root string) {
	t.Helper()
	d, e := os.OpenRoot(root)
	if e != nil {
		t.Fatal(e)
	}
	defer d.Close()
	f := spaces.Format{Version: 5, LibraryID: testLineage}
	c := f.NewCanvas(f.NewSpace("personal", ""), "test-board", "Reader")
	if e = spaces.Write(d, testBoard+"/canvas.json", c); e != nil {
		t.Fatal(e)
	}
}

func testTranscript(id string) string {
	f := spaces.Format{Version: 5, LibraryID: testLineage}
	return testSpace + "conversations/" + (spaces.Conversation{ID: id}).Key(f) + "/turns.jsonl"
}

func putTranscript(t *testing.T, root, id, body string) string {
	t.Helper()
	d, err := os.OpenRoot(root)
	if err != nil {
		t.Fatal(err)
	}
	defer d.Close()
	c, err := spaces.Load(d)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = c.ChangeAssistant(d, id, "", "", []byte(body)); err != nil {
		t.Fatal(err)
	}
	return testTranscript(id)
}

// Move a transcript between two native owners. Both path tombstones and
// the new binding must reach the peer together.
func moveTranscript(t *testing.T, root, old, owner string) string {
	t.Helper()
	d, err := os.OpenRoot(root)
	if err != nil {
		t.Fatal(err)
	}
	defer d.Close()
	f := spaces.Format{Version: 5, LibraryID: testLineage}
	s := f.NewSpace(owner, owner)
	if err = spaces.Write(d, s.Dir()+"/space.json", s); err != nil {
		t.Fatal(err)
	}
	chat := spaces.Conversation{SpaceID: s.ID, ID: "s1", Kind: "assistant"}
	dir := chat.Dir(f, s)
	if err = spaces.Write(d, dir+"/conversation.json", chat); err != nil {
		t.Fatal(err)
	}
	dest := dir + "/turns.jsonl"
	if err = d.Rename(old, dest); err != nil {
		t.Fatal(err)
	}
	if err = d.RemoveAll(filepath.Dir(old)); err != nil {
		t.Fatal(err)
	}
	return dest
}

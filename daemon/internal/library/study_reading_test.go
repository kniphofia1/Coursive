package library

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
)

func TestReadingPositionMovesBetweenDevicesAndPreservesSource(t *testing.T) {
	ctx := context.Background()
	a, _ := reviewFixture(t)
	b, _ := reviewFixture(t)
	material := strings.Repeat("a", 64)
	const mac, tablet = "111111111111", "222222222222"
	for _, lib := range []*Library{a, b} {
		d, err := lib.StudyCanvas(ctx, "one")
		if err != nil {
			t.Fatal(err)
		}
		if _, err = lib.SaveStudyCanvas(ctx, "one", d); err != nil {
			t.Fatal(err)
		}
	}
	rel := filepath.Join(boardDir(t, a, lectureBoard(t, a, "one")), "study-reading", material)
	before, err := a.StudyCanvas(ctx, "one")
	if err != nil {
		t.Fatal(err)
	}
	get := func(lib *Library) *canvas.ReadingPosition {
		t.Helper()
		v, e := lib.StudyReadingPosition(ctx, "one", material, "", nil)
		if e != nil {
			t.Fatal(e)
		}
		return v
	}
	put := func(lib *Library, dev string, at float64) *canvas.ReadingPosition {
		t.Helper()
		v, e := lib.StudyReadingPosition(ctx, "one", material, dev, &canvas.ReadingPosition{Quote: "同一句", Heading: "上下文切换", Section: 12, Occurrence: 1, Ratio: at})
		if e != nil {
			t.Fatal(e)
		}
		return v
	}
	copyRecord := func(from, to *Library, device string) {
		t.Helper()
		dir := to.Abs(filepath.Join(boardDir(t, to, lectureBoard(t, to, "one")), "study-reading", material))
		if e := os.MkdirAll(dir, 0700); e != nil {
			t.Fatal(e)
		}
		data, e := os.ReadFile(from.Abs(filepath.Join(boardDir(t, from, lectureBoard(t, from, "one")), "study-reading", material, device+".json")))
		if e != nil {
			t.Fatal(e)
		}
		if e = os.WriteFile(filepath.Join(dir, device+".json"), data, 0600); e != nil {
			t.Fatal(e)
		}
	}
	if got := get(a); got != nil {
		t.Fatal(got)
	}
	mark := put(a, mac, .8)
	copyRecord(a, b, mac)
	if got := get(b); got == nil || *got != *mark {
		t.Fatal(got)
	}
	back := put(b, tablet, .2)
	if back.Updated <= mark.Updated {
		t.Fatal("an intentional backward read must be newer")
	}
	copyRecord(b, a, tablet)
	if got := get(a); got == nil || *got != *back {
		t.Fatal(got)
	}
	if got := put(a, mac, .2); got.Updated != back.Updated {
		t.Fatal("retry changed position")
	}
	files, e := os.ReadDir(a.Abs(rel))
	if e != nil || len(files) != 2 {
		t.Fatal(files, e)
	}
	after, err := a.StudyCanvas(ctx, "one")
	if err != nil || after.BaseHash != before.BaseHash {
		t.Fatal("reading modified canvas")
	}
	n, e := a.CreateNotebook(ctx, "续读测试", "")
	if e != nil {
		t.Fatal(e)
	}
	v, e := a.StudyReadingPosition(canvas.StandaloneContext(ctx, n.ID), n.ID, material, "", nil)
	if e != nil || v != nil {
		t.Fatal("leaked another board's reading position", v, e)
	}
	if _, e = a.StudyReadingPosition(ctx, "one", "../other", mac, mark); !errors.Is(e, canvas.ErrStudyInvalid) {
		t.Fatal(e)
	}
}

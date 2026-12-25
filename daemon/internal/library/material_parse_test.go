package library

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/mineru"
)

type fixtureParser struct{ count atomic.Int32 }

func (*fixtureParser) Status() mineru.Status { return mineru.Status{Mode: "fixture", MaxBytes: 1024} }

func (p *fixtureParser) Parse(ctx context.Context, source, out string, progress mineru.Progress) (int, string, error) {
	p.count.Add(1)
	b, err := os.ReadFile(source)
	if err != nil {
		return 0, "", err
	}
	if err = os.MkdirAll(filepath.Join(out, "images"), 0700); err != nil {
		return 0, "", err
	}
	if err = os.WriteFile(filepath.Join(out, "images", "fig.png"), []byte("fixture"), 0600); err != nil {
		return 0, "", err
	}
	return 1, "fixture", os.WriteFile(filepath.Join(out, "full.md"), append([]byte("Prepared "), b...), 0600)
}

func TestFolderPDFPreparationIsExplicitSharedAndRebuildable(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	n, err := l.CreateCanvas(ctx, "paper", nil)
	if err != nil {
		t.Fatal(err)
	}
	_, err = l.UploadFolderMaterial(ctx, n.ID, "paper.pdf", strings.NewReader("equations"))
	if err != nil {
		t.Fatal(err)
	}
	if _, err = os.Stat(l.Abs("notebooks/" + n.ID + "/.coursive/mineru")); !errors.Is(err, os.ErrNotExist) {
		t.Fatal("eager parse", err)
	}
	parser := new(fixtureParser)
	var wg sync.WaitGroup
	results := make(chan canvas.ParseInfo, 2)
	for _, id := range []string{n.ID, n.ID} {
		wg.Add(1)
		go func() {
			defer wg.Done()
			info, err := l.PrepareFolderPDF(ctx, id, "paper.pdf", parser)
			if err != nil {
				t.Error(err)
				return
			}
			results <- info
		}()
	}
	wg.Wait()
	close(results)
	var md string
	for result := range results {
		if md != "" && md != result.MD {
			t.Fatal("tabs use distinct caches")
		}
		md = result.MD
	}
	if parser.count.Load() != 1 || !strings.Contains(md, "/.coursive/mineru/") {
		t.Fatalf("count=%d, path=%q", parser.count.Load(), md)
	}
	f, derived, err := l.OpenDerivedMaterial(md)
	if err != nil || !derived {
		t.Fatal(err)
	}
	f.Close()
	if _, _, err := l.OpenDerivedMaterial(strings.TrimSuffix(md, "full.md") + "parse.json"); !errors.Is(err, canvas.ErrStudyInvalid) {
		t.Fatal("exposed cache receipts")
	}
	if err = os.Remove(l.Abs(md)); err != nil {
		t.Fatal(err)
	}
	if _, err = l.PrepareFolderPDF(ctx, n.ID, "paper.pdf", parser); err != nil {
		t.Fatal(err)
	}
	if parser.count.Load() != 2 {
		t.Fatal("missing cache was not rebuilt")
	}
	_, err = l.MoveFolderMaterial(ctx, n.ID, "paper.pdf", "review.pdf")
	if err != nil {
		t.Fatal(err)
	}
	if _, err = l.PrepareFolderPDF(ctx, n.ID, "review.pdf", parser); err != nil || parser.count.Load() != 2 {
		t.Fatal("rename triggered remote parse", err)
	}
}

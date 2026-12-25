// Package v4 builds a synthetic historical library in a fresh test directory.
package v4

import (
	"bytes"
	"crypto/sha256"
	_ "embed"
	"encoding/json"
	"fmt"
	"image"
	"image/png"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvasfiles"
	"github.com/walkerkiller/coursive/daemon/internal/pdftest"
)

//go:embed library.json
var records []byte

//go:embed clip.bin
var video []byte

const Lecture = "courses/c/l"

func Build(t *testing.T) string {
	t.Helper()
	dir := t.TempDir()
	must := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	var doc struct {
		Files  map[string]json.RawMessage
		Text   map[string]string
		Canvas json.RawMessage
	}
	must(json.Unmarshal(records, &doc))
	name := func(rel string) string { return filepath.Join(dir, filepath.FromSlash(rel)) }
	write := func(rel string, data []byte) {
		must(os.MkdirAll(filepath.Dir(name(rel)), 0700))
		must(os.WriteFile(name(rel), data, 0600))
	}
	for rel, data := range doc.Files {
		write(rel, data)
	}
	for rel, data := range doc.Text {
		write(rel, []byte(data))
	}
	var slide bytes.Buffer
	must(png.Encode(&slide, image.NewRGBA(image.Rect(0, 0, 8, 8))))
	write(Lecture+"/slides/1.png", slide.Bytes())
	for _, rel := range []string{"/courseware/slides.pdf", "/study-assets/doc/source.pdf"} {
		p := name(Lecture + rel)
		must(os.MkdirAll(filepath.Dir(p), 0700))
		pdftest.WriteTwoPagePDF(t, p)
	}
	write(Lecture+"/video.mp4", video)
	write("courses/c/materials/录像/Lecture.mp4", video)
	stamp := time.Unix(1700000000, 0)
	must(os.Chtimes(name(Lecture+"/video.mp4"), stamp, stamp))
	receipt, err := json.Marshal(map[string]any{"size": len(video), "sha256": fmt.Sprintf("%x", sha256.Sum256(video)), "modified_ns": stamp.UnixNano(), "destination": "录像/Lecture.mp4"})
	must(err)
	write(fmt.Sprintf("courses/c/canvas-material-receipts/%x.json", sha256.Sum256([]byte("l/video.mp4"))), receipt)
	parts := name(Lecture + "/study-parts")
	must(os.MkdirAll(parts, 0700))
	root, err := os.OpenRoot(parts)
	must(err)
	defer root.Close()
	first := bytes.Replace(doc.Canvas, []byte("前😀后"), []byte("前😀初"), 1)
	first = bytes.Replace(first, []byte(`"revision": 2`), []byte(`"revision": 1`), 1)
	base, err := canvasfiles.SaveRevision(root, canvasfiles.View{}, first, stamp.UnixMilli())
	must(err)
	_, err = canvasfiles.SaveRevision(root, base, doc.Canvas, stamp.UnixMilli()+1)
	must(err)
	return dir
}

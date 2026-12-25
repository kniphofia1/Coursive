package library

import (
	"archive/zip"
	"bytes"
	"encoding/binary"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/pluginfabric"
)

func TestShareAndReconnectAllAnchors(t *testing.T) {
	checkShareAndReconnect(t, 6<<20, "")
}

func TestShareFourGiBAndReconnectAllAnchors(t *testing.T) {
	if testing.Short() || os.Getenv("COURSIVE_TEST_4GIB") != "1" {
		t.Skip("set COURSIVE_TEST_4GIB=1 to enable full-size video verification")
	}
	checkShareAndReconnect(t, 4<<30, os.Getenv("COURSIVE_TEST_FFMPEG"))
}

func checkShareAndReconnect(t *testing.T, size int64, decoder string) {
	t.Helper()
	ctx := t.Context()
	sender, _ := reviewFixture(t)
	receiver, _ := reviewFixture(t)
	nb, e := sender.CreateCanvas(ctx, "Notes", nil)
	if e != nil {
		t.Fatal(e)
	}
	d, e := sender.NotebookCanvas(ctx, nb.ID, nil)
	if e != nil {
		t.Fatal(e)
	}
	dir := t.TempDir()
	name := filepath.Join(dir, "movie.mp4")
	if decoder != "" {
		if out, err := exec.CommandContext(ctx, decoder, "-loglevel", "error", "-f", "lavfi", "-i", "testsrc2=size=128x72:rate=10:duration=126", "-c:v", "mpeg4", "-movflags", "+faststart", name).CombinedOutput(); err != nil {
			t.Fatal(err, string(out))
		}
	}
	f, e := os.OpenFile(name, os.O_CREATE|os.O_RDWR, 0600)
	if e != nil {
		t.Fatal(e)
	}
	if decoder != "" {
		st, e := f.Stat()
		if e != nil {
			t.Fatal(e)
		}
		// Legal ISO BMFF free-space box. Keep a valid movie with sparse padding.
		h := binary.BigEndian.AppendUint32(nil, uint32(size-st.Size()))
		if _, e = f.WriteAt(append(h, []byte("free")...), st.Size()); e != nil {
			t.Fatal(e)
		}
	}
	if e = f.Truncate(size); e != nil {
		t.Fatal(e)
	}
	if _, e = f.WriteAt([]byte("source-unique-frame"), size-25); e != nil {
		t.Fatal(e)
	}
	m, e := canvas.FingerprintVideo(ctx, f)
	f.Close()
	if e != nil || !m.Valid() || m.Size != size {
		t.Fatal(m, e)
	}
	const secret = "never-export-this-subtitle"
	transcript := &pluginfabric.Transcript{Provider: "demo/video", MediaRef: "clip", Cues: []pluginfabric.Cue{{Start: 0, End: 3000, Text: secret}}}
	card := func(id, kind string) canvas.StudyObject {
		return canvas.StudyObject{ID: id, Type: kind, Layer: d.Layers[0].ID, W: 300, H: 180}
	}
	movie := card("movie", "video")
	movie.MediaRef = &m
	movie.Transcript = transcript
	movie.Text = secret
	movie.Title = secret
	imported := card("linked", "text")
	imported.Generation, imported.Transcript, imported.Text = "transcript", transcript, secret
	d.Objects = append(d.Objects, movie, imported)
	for i := 0; i < 100; i++ {
		note := card(fmt.Sprintf("n-%d", i), "text")
		note.Text = fmt.Sprintf("Original note %d", i)
		note.Sources = []canvas.StudyAnchor{{ID: fmt.Sprintf("anchor-%d", i), Kind: "video", ObjectID: movie.ID, TimeStartMs: int64(1234 * i), Quote: secret}}
		note.Sources[0].TimeEndMs = note.Sources[0].TimeStartMs + 100
		d.Objects = append(d.Objects, note)
	}
	if _, e = sender.NotebookCanvas(ctx, nb.ID, &d); e != nil {
		t.Fatal(e)
	}
	if _, e = sender.PatchCardMemory(ctx, nb.ID, movie.ID, canvas.CardMemoryPatch{Summary: ptr(secret)}); e != nil {
		t.Fatal(e)
	}
	if _, e = sender.StudyConversation(canvas.StandaloneContext(ctx, nb.ID), nb.ID, "chat", &canvas.StudyConversation{ID: "chat", Version: 2, ContextScope: "selected", Turns: []canvas.StudyTurn{}}); e != nil {
		t.Fatal(e)
	}
	if n, e := sender.BindVideos(ctx, []canvas.MediaRef{m}, name, 0); e != nil || n != 1 {
		t.Fatal(n, e)
	}
	var b bytes.Buffer
	if _, e = sender.ExportCanvasBundleMode(ctx, nb.ID, "", &b, -1, ""); e != nil {
		t.Fatal(e)
	}
	a, e := zip.NewReader(bytes.NewReader(b.Bytes()), int64(b.Len()))
	if e != nil {
		t.Fatal(e)
	}
	if len(a.File) != 2 {
		t.Fatal("unreferenced files included", len(a.File))
	}
	for _, entry := range a.File {
		if entry.Name != "manifest.json" && entry.Name != "document.json" {
			t.Fatal(entry.Name)
		}
		stream, e := entry.Open()
		if e != nil {
			t.Fatal(e)
		}
		raw, e := io.ReadAll(stream)
		stream.Close()
		if e != nil {
			t.Fatal(e)
		}
		for _, forbidden := range []string{secret, "source-unique-frame", "memory.json", "conversations/", "movie.mp4", "file://", "\"transcript\"", "study-assets", "video_sha256"} {
			if bytes.Contains(raw, []byte(forbidden)) {
				t.Fatal(entry.Name, forbidden)
			}
		}
	}
	got, e := receiver.ImportCanvasBundle(ctx, bytes.NewReader(b.Bytes()), int64(b.Len()))
	if e != nil {
		t.Fatal(e)
	}
	doc, e := receiver.NotebookCanvas(ctx, got.ID, nil)
	if e != nil {
		t.Fatal(e)
	}
	if _, _, e = receiver.BoundVideo(ctx, m); e == nil {
		t.Fatal("sender device binding travelled")
	}
	if e = os.Rename(name, filepath.Join(dir, "renamed.mp4")); e != nil {
		t.Fatal(e)
	}
	started := time.Now()
	n, e := receiver.BindVideos(ctx, []canvas.MediaRef{m}, dir, 137)
	if e != nil || n != 1 {
		t.Fatal(n, e)
	}
	t.Logf("%d bytes verified, %d-byte package, renamed folder match %s", size, b.Len(), time.Since(started))
	r, offset, e := receiver.BoundVideo(ctx, m)
	if e != nil || offset != 137 {
		t.Fatal(e, offset)
	}
	defer r.Close()
	seen := 0
	for _, o := range doc.Objects {
		if o.ID == movie.ID && (o.MediaRef == nil || *o.MediaRef != m || o.Path != "" || o.Title != "" || o.Transcript != nil) {
			t.Fatal(o)
		}
		if !strings.HasPrefix(o.ID, "n-") {
			continue
		}
		if len(o.Sources) != 1 || o.Sources[0].ObjectID != movie.ID || o.Sources[0].TimeStartMs+offset != int64(seen*1234+137) || o.Text != fmt.Sprintf("Original note %d", seen) {
			t.Fatal(o)
		}
		if decoder != "" {
			ms := o.Sources[0].TimeStartMs + offset
			frame, e := exec.CommandContext(ctx, decoder, "-loglevel", "error", "-ss", fmt.Sprintf("%.3f", float64(ms)/1000), "-i", r.Name(), "-frames:v", "1", "-pix_fmt", "gray", "-f", "rawvideo", "-").Output()
			if e != nil || len(frame) != 128*72 {
				t.Fatal(ms, e, len(frame))
			}
		}
		seen++
	}
	if seen != 100 {
		t.Fatal(seen)
	}
	if e = receiver.ForgetVideo(ctx, m); e != nil {
		t.Fatal(e)
	}
	if _, e = os.Stat(filepath.Join(dir, "renamed.mp4")); e != nil {
		t.Fatal(e)
	}
	if _, _, e = receiver.BoundVideo(ctx, m); e == nil {
		t.Fatal("binding retained")
	}
}

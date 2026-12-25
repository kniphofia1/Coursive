package library

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
)

func TestClipCacheRetainsFrameAndTranscriptAndRebuildsMissingFrame(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	n, err := l.CreateCanvas(ctx, "Recording", nil)
	if err != nil {
		t.Fatal(err)
	}
	id := n.ID
	raw := id
	if _, err = l.UploadFolderMaterial(ctx, id, "clip.mp4", strings.NewReader("recording")); err != nil {
		t.Fatal(err)
	}
	placed, err := l.PlaceFolderMaterial(ctx, id, "clip.mp4")
	if err != nil {
		t.Fatal(err)
	}
	doc, err := l.NotebookCanvas(ctx, raw, nil)
	if err != nil {
		t.Fatal(err)
	}
	card := placed.Objects[0]
	card.Layer = doc.Layers[0].ID
	doc.Objects = append(doc.Objects, card)
	if _, err = l.NotebookCanvas(ctx, raw, &doc); err != nil {
		t.Fatal(err)
	}
	calls := 0
	prepare := func(frame, speech bool) canvas.StudyMediaClip {
		t.Helper()
		clip, err := l.PrepareStudyClip(canvas.StandaloneContext(ctx, raw), raw, card.ID, 0, 1000, frame, speech, func(ctx context.Context, f *os.File, dir string) (canvas.StudyMediaClip, error) {
			calls++
			clip := canvas.StudyMediaClip{}
			if frame {
				clip.ImagePath = "frame.png"
				if err := os.WriteFile(filepath.Join(dir, "frame.png"), []byte("png"), 0600); err != nil {
					return clip, err
				}
			}
			if speech {
				clip.Text = "[0–1000 ms] fixture"
				clip.Availability = "timestamped_transcript"
			}
			return clip, nil
		})
		if err != nil {
			t.Fatal(err)
		}
		return clip
	}
	prepare(false, true)
	both := prepare(true, false)
	if both.Text == "" || both.ImagePath == "" || both.Availability != "timestamped_transcript" {
		t.Fatal(both)
	}
	if again := prepare(true, true); again != both || calls != 2 {
		t.Fatalf("repeat: %+v, %d calls", again, calls)
	}
	if err := os.Remove(l.Abs(both.ImagePath)); err != nil {
		t.Fatal(err)
	}
	if again := prepare(true, false); calls != 3 || again.Text != both.Text {
		t.Fatal("missing frame was not restored", again, calls)
	}
}

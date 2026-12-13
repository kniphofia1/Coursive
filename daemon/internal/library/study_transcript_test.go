package library

import (
	"errors"
	"github.com/walkerkiller/coursive/daemon/internal/pluginfabric"
	"testing"
)

func TestTranscriptCardReopensAndRejectsBadRanges(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	d, e := l.StudyCanvas(ctx, "one")
	if e != nil {
		t.Fatal(e)
	}
	d.Objects = append(d.Objects, StudyObject{Type: "text", Generation: "transcript", Format: "text", ID: "cue", Layer: "main", W: 520, H: 380, Text: "Turn the page.", Transcript: &pluginfabric.Transcript{Provider: "demo/source", MediaRef: "video.1", Cues: []pluginfabric.Cue{{Start: 258000, End: 260000, Text: "Turn the page."}}}})
	if _, e = l.SaveStudyCanvas(ctx, "one", d); e != nil {
		t.Fatal(e)
	}
	d, e = l.StudyCanvas(ctx, "one")
	if e != nil || d.Objects[1].Transcript.Cues[0].Start != 258000 {
		t.Fatal(d, e)
	}
	d.Objects[1].Transcript.Cues[0].End = 258000
	if _, e = l.SaveStudyCanvas(ctx, "one", d); !errors.Is(e, ErrStudyInvalid) {
		t.Fatal("zero range", e)
	}
}

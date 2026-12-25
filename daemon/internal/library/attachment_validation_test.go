package library

import (
	"bytes"
	"errors"
	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"math"
	"testing"
)

func TestSnapshotRejectsInvalidMetadataBeforePublication(t *testing.T) {
	l, _ := reviewFixture(t)
	s := canvas.StudySnapshotSelection{Bounds: []float64{0, 0, math.NaN(), 20}}
	a, err := l.SaveStudyAttachment(t.Context(), "one", bytes.NewReader(snapshotPNG(t)), s)
	if !errors.Is(err, canvas.ErrStudyInvalid) || a.Resource != "" {
		t.Fatalf("invalid geometry produced attachment %q with %v", a.Resource, err)
	}
}

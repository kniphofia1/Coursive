package asr

import (
	"context"

	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/media"
)

type singleChunk struct{ media.MediaProvider }

func (singleChunk) Duration(context.Context, string, bool) (float64, error) { return 1, nil }

type switchEngine func()

func (s switchEngine) Transcribe(context.Context, string, Stage) ([]Utterance, error) {
	s()
	return []Utterance{{Text: "fixture", StartMs: 0, EndMs: 900}}, nil
}

func TestPoolAttributesCompletedWorkToReservedEngine(t *testing.T) {
	p := newPool(filepath.Join(t.TempDir(), "usage.json"), nil)
	p.Media = singleChunk{}
	p.SetLocal("first", "", "one", switchEngine(func() {
		p.SetLocal("second", "", "two", &fake{})
	}))
	audio := filepath.Join(t.TempDir(), "a")
	if err := os.WriteFile(audio, []byte("fixture"), 0600); err != nil {
		t.Fatal(err)
	}
	var final string
	_, id, err := p.TranscribeLocal(t.Context(), audio, func(label string, frac float64) {
		if frac == 1 {
			final = label
		}
	})
	if err != nil || id != LocalID {
		t.Fatalf("transcribe: %s %v", id, err)
	}
	_, channels, events := p.Status()
	if len(events) != 1 || events[0].Channel != "first" || !strings.Contains(final, "first") || channels[0].Name != "second" {
		t.Fatalf("event=%v progress=%q current=%v", events, final, channels)
	}
}

func TestPoolConfigurationIsOwnedByPool(t *testing.T) {
	p := testPool(t, &fake{}, &fake{})
	disabled := []string{"a"}
	p.SetConfig(PoolConfig{Disabled: disabled})
	disabled[0] = "b"
	cfg, st, _ := p.Status()
	if st[0].Enabled {
		t.Error("caller changed pooled configuration")
	}
	cfg.Disabled[0] = "b"
	if _, st, _ := p.Status(); st[0].Enabled {
		t.Error("status changed pooled configuration")
	}
}

func TestPoolSaveDoesNotFollowFixedScratchSymlink(t *testing.T) {
	p := testPool(t, &fake{}, &fake{})
	target := filepath.Join(t.TempDir(), "other")
	if err := os.WriteFile(target, []byte("retain"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(target, p.state+".tmp"); err != nil {
		t.Skip(err)
	}
	p.save()
	if b, e := os.ReadFile(target); e != nil || string(b) != "retain" {
		t.Fatal("other file was replaced", e)
	}
	if fi, e := os.Lstat(p.state); e != nil || !fi.Mode().IsRegular() {
		t.Fatal("missing snapshot", e)
	}
}

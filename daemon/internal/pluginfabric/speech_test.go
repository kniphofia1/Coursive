package pluginfabric

import (
	"context"
	"errors"
	"os"
	"strings"
	"testing"
)

func TestSpeechLocalFallbackAndBoundedReplay(t *testing.T) {
	var neural, system int
	service := Speech{
		Neural: func(context.Context, Utterance) ([]byte, error) { neural++; return nil, errors.New("no local model") },
		System: func(context.Context, Utterance) ([]byte, error) { system++; return []byte("RIFF0000WAVEtest"), nil },
	}
	u := Utterance{"example", "en-US"}
	a := service.Speak(t.Context(), u)
	if a.Status != "ready" || a.Cached {
		t.Fatal(a)
	}
	a.Audio[0] = 0
	b := service.Speak(t.Context(), u)
	if !b.Cached || b.Audio[0] != 'R' || system != 1 || neural != 1 {
		t.Fatal(b)
	}
	for i := range 70 {
		service.Speak(t.Context(), Utterance{Text: strings.Repeat("x", i+1)})
	}
	if len(service.clips) != 64 || service.Speak(t.Context(), u).Cached {
		t.Fatal("cache not bounded")
	}
	if SpeechProvider().Service.Validate() != nil || SpeechProvider().Service.Boundary != BoundaryLocal {
		t.Fatal("provider")
	}
}
func TestSpeechRefusesInvalidAndCancelledRequests(t *testing.T) {
	s := Speech{System: func(context.Context, Utterance) ([]byte, error) { t.Fatal("called"); return nil, nil }}
	for _, u := range []Utterance{{"x", "--voice"}, {"", ""}, {"\x00", "en"}, {strings.Repeat("x", 501), "en"}} {
		if s.Speak(t.Context(), u).Status != "unavailable" {
			t.Fatal(u)
		}
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if s.Speak(ctx, Utterance{Text: "ok"}).Audio != nil {
		t.Fatal("cancelled")
	}
}
func TestSpeechDesktopFixture(t *testing.T) {
	if os.Getenv("COURSIVE_REQUIRE_VOICE") != "1" {
		// CI runners may have no voices. A missing engine must return without audio.
		s := Speech{}
		if s.Speak(t.Context(), Utterance{Text: "test"}).Audio != nil {
			t.Fatal("unexpected audio")
		}
		return
	}
	s := Speech{System: SystemVoice}
	res := s.Speak(t.Context(), Utterance{"Page two.", "en-US"})
	if res.Status != "ready" || len(res.Audio) < 500 || !res.Cached && !s.Speak(t.Context(), Utterance{"Page two.", "en-US"}).Cached {
		t.Fatalf("status=%s bytes=%d", res.Status, len(res.Audio))
	}
	t.Logf("offline speech: %d bytes", len(res.Audio))
}

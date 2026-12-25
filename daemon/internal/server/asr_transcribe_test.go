package server

import (
	"context"
	"errors"
	"github.com/walkerkiller/coursive/daemon/internal/asr"
	"os"
	"testing"
)

type voiceProbe struct {
	local, cloud int
	path         string
	fail         bool
}

func (p *voiceProbe) TranscribeLocal(_ context.Context, path string, _ asr.Stage) ([]asr.Utterance, string, error) {
	p.local++
	p.path = path
	b, err := os.ReadFile(path)
	if err != nil || len(b) != 3244 || string(b[:4]) != "RIFF" || p.fail {
		return nil, "", errors.New("local failed")
	}
	return []asr.Utterance{{Text: "笔记"}}, "", nil
}
func (p *voiceProbe) Transcribe(context.Context, string, asr.Stage) ([]asr.Utterance, string, error) {
	p.cloud++
	return nil, "", nil
}
func TestDictationNoImplicitCloud(t *testing.T) {
	p := &voiceProbe{}
	in := dictationInput{PCM: make([]byte, 3200)}
	if _, err := dictate(t.Context(), p, false, in); err == nil || p.cloud != 0 {
		t.Fatal("implicit cloud")
	}
	in.AllowCloud = true
	if _, err := dictate(t.Context(), p, true, in); err != nil || p.local != 1 || p.cloud != 0 {
		t.Fatal(err)
	}
	if _, err := os.Stat(p.path); !os.IsNotExist(err) {
		t.Fatal("recording retained")
	}
	p.fail = true
	if _, err := dictate(t.Context(), p, true, in); err == nil || p.cloud != 0 {
		t.Fatal("local failure leaked")
	}
	if _, err := dictate(t.Context(), p, false, in); err != nil || p.cloud != 1 {
		t.Fatal(err)
	}
}

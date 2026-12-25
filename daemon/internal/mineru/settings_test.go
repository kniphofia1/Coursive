package mineru

import (
	"bytes"
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestSettingsPublishBeforeActivation(t *testing.T) {
	p := filepath.Join(t.TempDir(), "settings")
	s := NewService(p, func(string) (string, error) { return "sealed", nil }, nil)
	if err := os.Mkdir(p, 0700); err != nil {
		t.Fatal(err)
	}
	token, auto := "test-only-secret", false
	if err := s.Update(&token, nil, &auto); err == nil || strings.Contains(err.Error(), token) {
		t.Fatalf("save should fail safely: %v", err)
	}
	if s.Status().Configured || !s.AutoParse() {
		t.Fatal("unpublished settings went live")
	}
	if err := os.Remove(p); err != nil {
		t.Fatal(err)
	}
	if err := s.Update(&token, nil, &auto); err != nil {
		t.Fatal(err)
	}
	b, err := os.ReadFile(p)
	if err != nil || bytes.Contains(b, []byte(token)) || !bytes.Contains(b, []byte("sealed")) {
		t.Fatal("sealed settings were not published")
	}
	entries, err := os.ReadDir(filepath.Dir(p))
	if err != nil || len(entries) != 1 {
		t.Fatal("scratch file was not removed")
	}
}

func TestUnreadableSettingsNeverSelectFlashOrOverwrite(t *testing.T) {
	for _, raw := range []string{`{"token_sealed":`, `null`, `{"token_sealed":"bad"}`} {
		p := filepath.Join(t.TempDir(), "settings")
		if err := os.WriteFile(p, []byte(raw), 0600); err != nil {
			t.Fatal(err)
		}
		s := NewService(p, nil, func(string) (string, error) { return "partial", errors.New("fake private input") })
		if s.Status().Configured || s.AutoParse() {
			t.Error("invalid credentials activated")
		}
		if err := s.Update(nil, nil, new(false)); err == nil || strings.Contains(err.Error(), "private") {
			t.Error("invalid settings must be preserved")
		}
		if _, mode, err := s.Parse(context.Background(), p, p+".output", nil); err == nil || mode != "" {
			t.Errorf("selected %q with invalid settings", mode)
		}
		if b, err := os.ReadFile(p); err != nil || string(b) != raw {
			t.Fatal("damaged original replaced")
		}
		if strings.Contains(raw, "bad") {
			if err := s.Update(new(""), nil, nil); err != nil {
				t.Fatal("explicit credential reset must work", err)
			}
		}
	}
}

package datasync

import (
	"errors"
	"os"
	"testing"
	"time"
)

func TestConnectionObserversCanReconnect(t *testing.T) {
	s, _ := folderFixture(t)
	first, second := t.TempDir(), t.TempDir()
	events := 0
	s.Publish = func(kind string, data any) {
		if kind != "sync_changed" {
			return
		}
		events++
		switch events {
		case 1:
			if err := s.Disconnect(); err != nil {
				t.Errorf("disconnect from configuration observer: %v", err)
			}
		case 2:
			if _, err := s.Configure(t.Context(), Settings{Kind: "folder", LocalFolder: second}); err != nil {
				t.Errorf("reconnect from disconnect observer: %v", err)
			}
		}
	}
	configureTest(t, s, first)
	if events != 3 || s.Status().LocalFolder != second {
		t.Fatalf("events=%d destination=%q", events, s.Status().LocalFolder)
	}
}

func TestCredentialReaderCanInspectStatus(t *testing.T) {
	s, _ := folderFixture(t)
	if err := os.WriteFile(s.path(), []byte(`{"url":"https://example.test/","user":"me","pass_sealed":"fixture"}`), 0600); err != nil {
		t.Fatal(err)
	}
	s.Unseal = func(string) (string, error) {
		if !s.Status().HasPassword {
			return "", errors.New("no credential")
		}
		return "ok", nil
	}
	done := make(chan error, 1)
	go func() {
		pass, err := s.webdavPassword("https://example.test/", "me", nil)
		if err == nil && pass != "ok" {
			err = errors.New("credential was lost")
		}
		done <- err
	}()
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("reentrant status blocked")
	}
}

func TestMalformedSyncConfigCannotBeReplacedByDefaults(t *testing.T) {
	s, _ := folderFixture(t)
	const broken = `{"url":"https://example.test/","pass_sealed":"fixture","auto": 123}`
	if err := os.WriteFile(s.path(), []byte(broken), 0600); err != nil {
		t.Fatal(err)
	}
	if s.Status().Configured {
		t.Error("accepted partially decoded configuration")
	}
	s.DeviceID()
	if _, err := s.SetAuto(true); err == nil {
		t.Error("reported success over damaged configuration")
	}
	if b, err := os.ReadFile(s.path()); err != nil || string(b) != broken {
		t.Fatal("damaged configuration not preserved", err)
	}
}

package notion

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"testing"
)

func configureFixture(t *testing.T, s *Service) {
	t.Helper()
	if _, err := s.Connect(t.Context(), "ntn_good1234"); err != nil {
		t.Fatal(err)
	}
	id := "00000000000000000000000000parent"
	if _, err := s.Configure(t.Context(), &id, nil); err != nil {
		t.Fatal(err)
	}
}

func TestSyncObserverCanStartAnotherRound(t *testing.T) {
	_, s, _ := setup(t)
	configureFixture(t, s)
	count := 0
	s.Publish = func(kind string, _ any) {
		if kind != "notion_synced" {
			return
		}
		count++
		if count == 1 {
			if s.Status().Running {
				t.Error("completed round still marked active")
			}
			if _, err := s.Sync(t.Context(), false); err != nil {
				t.Error(err)
			}
		}
	}
	if _, err := s.Sync(t.Context(), false); err != nil {
		t.Fatal(err)
	}
	if count != 2 {
		t.Fatalf("got %d completion events", count)
	}
}

func TestDisconnectedSyncCannotResurrectState(t *testing.T) {
	_, s, _ := setup(t)
	configureFixture(t, s)
	entered, release := make(chan struct{}), make(chan struct{})
	s.Docs = func(ctx context.Context) ([]Doc, error) { close(entered); <-release; return nil, ctx.Err() }
	done := make(chan error, 1)
	go func() { _, err := s.Sync(t.Context(), false); done <- err }()
	<-entered
	s.Disconnect()
	close(release)
	if err := <-done; !errors.Is(err, context.Canceled) {
		t.Errorf("sync continued after disconnect: %v", err)
	}
	if _, err := os.Stat(s.Path); !os.IsNotExist(err) {
		t.Errorf("state recreated: %v", err)
	}
	if st := s.Status(); st.Connected || st.Running || st.RootURL != "" || st.Last != nil {
		t.Error("stale status")
	}
}

func TestPublicationFailureLeavesConnectionUnchanged(t *testing.T) {
	_, s, _ := setup(t)
	s.Path = filepath.Join(t.TempDir(), "occupied")
	if err := os.Mkdir(s.Path, 0700); err != nil {
		t.Fatal(err)
	}
	events := 0
	s.Publish = func(string, any) { events++ }
	if _, err := s.Connect(t.Context(), "ntn_good1234"); err == nil {
		t.Error("reported persisted credentials")
	}
	if s.Status().Connected || events != 0 {
		t.Error("published failed connection")
	}
}

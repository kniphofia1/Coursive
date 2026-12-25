package lms

import (
	"errors"
	"os"
	"testing"
)

func TestFailedRefreshNeverPublishesUncommittedNotifications(t *testing.T) {
	p := demo()
	s, news := newService(t, p)
	if err := s.Sync(t.Context()); err != nil {
		t.Fatal(err)
	}
	*news = nil
	p.as["c1"] = append(p.as["c1"], p.as["c1"][0])
	p.as["c1"][2].ID = "new"
	old := s.Path
	s.Path = t.TempDir()
	if err := s.Sync(t.Context()); !errors.Is(err, errStateNotSaved) {
		t.Fatalf("unreported refresh failure: %v", err)
	}
	if len(*news) != 0 {
		t.Error("notified before publishing")
	}
	if d, err := s.Detail("demo", "c1"); err != nil || len(d.Assignments) != 2 {
		t.Fatal("unpublished state was made visible", err)
	}
	if s.AutoLink([]Ref{{ID: "local", Title: "Physics"}}) {
		t.Error("reported a link without saving it")
	}
	if _, err := os.Stat(old); err != nil {
		t.Fatal(err)
	}
	s.Path = old
	if err := s.Sync(t.Context()); err != nil {
		t.Fatal(err)
	}
	if len(*news) == 0 {
		t.Error("retry lost pending notification")
	}
	if !s.AutoLink([]Ref{{ID: "local", Title: "Physics"}}) {
		t.Error("retry did not save the link")
	}
}

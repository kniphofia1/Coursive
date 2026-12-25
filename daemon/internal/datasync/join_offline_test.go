package datasync

import (
	"context"
	"encoding/json"
	"errors"
	"testing"
	"time"
)

func TestShadowJoinPinsVerifiedEdit(t *testing.T) {
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	dir := t.TempDir()
	a, b := newDevice(t), newDevice(t)
	configureTest(t, a.Service, dir)
	a.write(t, nativeNote, "base", time.Hour)
	published := Route{Target: nativeNote, Before: sum([]byte("base")), After: sum([]byte("base")), Size: 4}
	a.Mapping = &MigrationMap{Library: testLineage, Paths: map[string]Route{legacyNote: published}}
	a.sync(t)
	if _, err := b.Configure(ctx, Settings{Kind: "folder", LocalFolder: dir, Auto: true}); err != nil {
		t.Fatal(err)
	}
	original := folderBase{Library: testLineage, Version: 4, Files: map[string]folderEntry{
		legacyNote: {Entry: Entry{Hash: published.Before, Size: 4}, Clock: map[string]uint64{a.DeviceID(): 1}},
	}}
	raw, err := json.Marshal(original)
	if err != nil {
		t.Fatal(err)
	}
	writeFolderTest(t, b.Roots.Data, b.cfg.baseName(testLineage), string(raw))
	b.write(t, nativeNote, "offline", 0)
	peer, err := b.ProbeUpgrade(ctx, testLineage)
	if err != nil || peer == nil {
		t.Fatal("upgrade probe", err)
	}
	edit := Route{Target: nativeNote, Before: sum([]byte("offline")), After: sum([]byte("offline")), Size: 7}
	local := &MigrationMap{Library: testLineage, Paths: map[string]Route{legacyNote: edit}}
	bad := edit
	bad.Before, bad.After = sum([]byte("unknown")), sum([]byte("unknown"))
	if err = peer.Join(ctx, b.Roots.Library, &MigrationMap{Library: testLineage, Paths: map[string]Route{legacyNote: bad}}); !errors.Is(err, errLineage) {
		t.Fatalf("unverified route accepted: %v", err)
	}
	if err = peer.Join(ctx, b.Roots.Library, local); err != nil {
		t.Fatal(err)
	}
	for n := 0; n < 2; n++ {
		restarted := &Service{Roots: b.Roots, Mapping: local}
		adopted, err := restarted.AdoptJoinedBase()
		if err != nil || adopted != (n == 0) {
			t.Fatalf("adoption %d: %t %v", n, adopted, err)
		}
		if r, err := restarted.Sync(ctx); err != nil || r.Partial || r.Deleted != 0 {
			t.Fatalf("resume %d: %+v %v", n, r, err)
		}
		if local.Paths[legacyNote] != edit {
			t.Fatal("modified migration ledger")
		}
	}
	a.sync(t)
	if a.read(nativeNote) != "offline" || b.read(nativeNote) != "offline" {
		t.Fatal("lost offline edit")
	}
}

func TestJoinRejectsUnboundReceipt(t *testing.T) {
	s, root := folderFixture(t)
	s.Mapping = &MigrationMap{Library: testLineage}
	writeFolderTest(t, root, joinedReceipt, `{"base":{"library":"`+testLineage+`","version":5},"copies":{"library/unknown":{}}}`)
	if _, err := s.AdoptJoinedBase(); !errors.Is(err, errLineage) {
		t.Fatalf("accepted a receipt for an unknown input: %v", err)
	}
}

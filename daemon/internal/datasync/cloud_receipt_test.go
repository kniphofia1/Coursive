package datasync

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"testing"
)

type countingJournal struct {
	reads   int
	receipt string
	fail    bool
}

func (j *countingJournal) CloudReceipt(context.Context, string, string) (int64, string, error) {
	j.reads++
	return 0, "", nil
}
func (*countingJournal) QueueCloud(context.Context, string, string, map[string]int64) error {
	return nil
}
func (j *countingJournal) AckCloud(_ context.Context, _, _ string, _ int64, receipt string) error {
	if j.fail {
		return errors.New("disk unavailable")
	}
	j.receipt = receipt
	return nil
}

func TestPinnedRoundOnlyReusesCommittedHeadsForSameLibraryAndTarget(t *testing.T) {
	journal := &countingJournal{}
	s := &Service{Cloud: journal}
	target := s.cfg.targetID()
	ctx := t.Context()
	const key = "devices/a.json"
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprint(w, `{"version":1,"cursor":9,"heads":{},"envelope":null}`)
	}))
	defer srv.Close()
	begin := func(library, account string, pin, hit bool) {
		t.Helper()
		before := journal.reads
		f := &CloudTransport{endpoint: srv.URL + "/", pinCompression: pin, client: srv.Client(), revisions: map[string]string{}}
		if err := s.beginCloud(ctx, f, library, account); err != nil {
			t.Fatal(err)
		}
		if (journal.reads == before) != hit || (string(f.round.heads[key]) == "verified") != hit {
			t.Fatalf("unexpected receipt reuse %v %v", journal.reads, f.round.heads)
		}
		f.round.heads[key] = []byte("uncommitted")
	}
	r := &cloudRound{library: "one", target: target, journal: journal, cursor: 9, heads: map[string][]byte{key: []byte("verified")}}
	journal.fail = true
	if s.acknowledgeCloud(ctx, r) == nil {
		t.Fatal("acknowledged failed write")
	}
	begin("one", target, true, false)
	journal.fail = false
	if err := s.acknowledgeCloud(ctx, r); err != nil {
		t.Fatal(err)
	}
	begin("one", target, true, true)
	begin("one", target, true, true)
	begin("one", target, false, false)
	begin("other", target, true, false)
	begin("one", "other", true, false)
	s.resetAutomaticSyncLocked()
	begin("one", target, true, false)
}

func TestRepeatedPortableParentsStillRejectAliasesAndFileCollisions(t *testing.T) {
	paths := map[string]bool{"one/two/first": true, "one/two/second": true}
	if err := validatePortableNames(paths); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"One/three", "one/TWO/third", "one", "one/two", "one/two/first/child"} {
		paths[name] = true
		if validatePortableNames(paths) == nil {
			t.Fatalf("accepted %q", name)
		}
		delete(paths, name)
	}
}

func TestPinnedReceiptPreservesWireBytesAndRejectsInvalidCachedHeads(t *testing.T) {
	ctx := t.Context()
	s := &Service{}
	journal := &countingJournal{}
	const name = "devices/a.json"
	head, err := json.Marshal(folderManifest{Format: folderFormat, Version: folderVersion, Device: "a", Library: "study", Files: map[string]folderEntry{}})
	if err != nil {
		t.Fatal(err)
	}
	r := &cloudRound{journal: journal, cursor: 42, library: "study", target: s.cfg.targetID(), heads: map[string][]byte{name: head}}
	if err = s.acknowledgeCloud(ctx, r); err != nil {
		t.Fatal(err)
	}
	b, err := json.Marshal(r.heads)
	if err != nil {
		t.Fatal(err)
	}
	if want := sum([]byte("42\n"+string(b))) + "\n" + string(b); journal.receipt != want {
		t.Fatal("receipt no longer readable by the existing journal")
	}
	test := func(data []byte) error {
		round := &cloudRound{heads: map[string][]byte{name: data}}
		f := &folderStorage{&CloudTransport{round: round, pinCompression: true}}
		_, _, err := s.mergeDeviceManifests(ctx, f, folderMarker{ID: "study"}, nil, false, func(string) bool { return true })
		return err
	}
	if err := test(head); err != nil {
		t.Fatal(err)
	}
	if test(append(head, '{')) == nil {
		t.Fatal("accepted trailing data in cached head")
	}
}

package datasync

import (
	"context"
	"encoding/json"
	"math"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func editFolderManifest(t *testing.T, remote, device string, edit func(*folderManifest)) {
	t.Helper()
	p := filepath.Join(remote, "devices", device+".json")
	b, err := os.ReadFile(p)
	if err != nil {
		t.Fatal(err)
	}
	var m folderManifest
	if err := json.Unmarshal(b, &m); err != nil {
		t.Fatal(err)
	}
	edit(&m)
	b, err = json.Marshal(m)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(p, b, 0600); err != nil {
		t.Fatal(err)
	}
}
func assertFolderBytes(t *testing.T, root, path, want string) {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(root, path))
	if err != nil || string(b) != want {
		t.Fatalf("%s changed: %q, %v", path, b, err)
	}
}

// Course-only paths describe a version 2 exchange. A v3 writer must only
// advertise the canonical, scoped destination, even for a tombstone.
func TestFolderRejectsLegacyDestinationInCurrentManifest(t *testing.T) {
	for _, path := range []string{"course-data/other/quizzes/q.json", "course-data/other/assistant/s.jsonl", "course-data/other/metadata.json", "data/agent/keys.json"} {
		t.Run(path, func(t *testing.T) {
			remote := t.TempDir()
			a, ar := folderFixture(t)
			b, br := folderFixture(t)
			writeFolderTest(t, ar, testContent+"courses/pilot/course.json", `{"id":"pilot"}`)
			configureTest(t, a, remote)
			configureTest(t, b, remote)
			runFolderTest(t, a)
			editFolderManifest(t, remote, a.cfg.DeviceID, func(m *folderManifest) {
				m.Files[path] = m.Files["library/"+testContent+"courses/pilot/course.json"]
			})
			if _, err := b.Sync(t.Context()); err == nil {
				t.Fatal("accepted forbidden path", path)
			}
			if _, err := os.Stat(filepath.Join(br, testContent+"courses/pilot/course.json")); !os.IsNotExist(err) {
				t.Fatal("partially applied", err)
			}
		})
	}
}
func TestFolderRefusesMalformedCourseIndex(t *testing.T) {
	a, ar := folderFixture(t)
	configureTest(t, a, t.TempDir())
	writeFolderTest(t, ar, testSpace+"space.json", "invalid")
	if _, err := a.Sync(t.Context()); err == nil {
		t.Fatal("published malformed course index")
	}
}
func TestFolderRejectsOversizedGenerationBeforeObjectRead(t *testing.T) {
	for _, tc := range []struct {
		name        string
		sizes       []int64
		alternative bool
	}{
		{"negative", []int64{-1}, false}, {"overflow", []int64{math.MaxInt64}, false}, {"object", []int64{(4 << 30) + 1}, false}, {"total", []int64{4 << 30, 4 << 30, 1}, false}, {"alternative", []int64{(4 << 30) + 1}, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			remote := t.TempDir()
			a, ar := folderFixture(t)
			b, br := folderFixture(t)
			writeFolderTest(t, ar, testContent+"courses/pilot/course.json", `{"id":"local-pilot"}`)
			configureTest(t, a, remote)
			configureTest(t, b, remote)
			runFolderTest(t, a)
			editFolderManifest(t, remote, a.cfg.DeviceID, func(m *folderManifest) {
				for i, size := range tc.sizes {
					e := Entry{Hash: strings.Repeat(string(rune('a'+i)), 64), Size: size}
					p := "library/" + testContent + "courses/pilot/video" + string(rune('a'+i)) + ".mp4"
					if tc.alternative {
						v := m.Files["library/"+testContent+"courses/pilot/course.json"]
						v.Frontier = []operation{{v.Entry, v.Clock}, {e, map[string]uint64{"remote": 1}}}
						m.Files["library/"+testContent+"courses/pilot/course.json"] = v
					} else {
						m.Files[p] = folderEntry{Entry: e, Clock: map[string]uint64{"remote": 1}}
					}
				}
			})
			_, err := b.Sync(context.Background())
			if err == nil || (!strings.Contains(err.Error(), "大小") && !strings.Contains(err.Error(), "暂存")) {
				t.Fatalf("must reject budget before opening missing object, got %v", err)
			}
			if _, err := os.Stat(filepath.Join(br, testContent+"courses/pilot/course.json")); !os.IsNotExist(err) {
				t.Fatal("partial generation installed")
			}
			staging, _ := filepath.Glob(filepath.Join(b.Roots.Data, "folder-stage-*"))
			if len(staging) != 0 {
				t.Fatal("staging leaked")
			}
		})
	}
}
func TestFolderCourseRecordsRoundTrip(t *testing.T) {
	remote := t.TempDir()
	a, ar := folderFixture(t)
	b, br := folderFixture(t)
	writeFolderTest(t, ar, testContent+"courses/pilot/course.json", `{"id":"local-pilot"}`)
	quiz := `{"quiz":{"course_id":"local-pilot"},"attempts":[]}`
	chat := "{\"type\":\"session\",\"id\":\"shared\"}\n{\"id\":\"first\"}\n"
	writeFolderTest(t, ar, testSpace+"quizzes/shared.json", quiz)
	writeFolderTest(t, a.Roots.Data, "agent/sessions-meta.json", `{"shared":{"course_id":"local-pilot","kind":"course"}}`)
	putTranscript(t, ar, "shared", chat)
	configureTest(t, a, remote)
	configureTest(t, b, remote)
	runFolderTest(t, a)
	runFolderTest(t, b)
	runFolderTest(t, b)
	assertFolderBytes(t, br, testSpace+"quizzes/shared.json", quiz)
	assertFolderBytes(t, br, testTranscript("shared"), chat)
	putTranscript(t, ar, "other", "{\"type\":\"session\",\"id\":\"other\"}\n")
	runFolderTest(t, a)
	runFolderTest(t, b)
	assertFolderBytes(t, br, testTranscript("other"), "{\"type\":\"session\",\"id\":\"other\"}\n")
}

func TestFolderScanFailureDoesNotPublishDeletion(t *testing.T) {
	for _, blockedKind := range []string{"notes directory", "note file", "quizzes directory", "sessions directory"} {
		t.Run(blockedKind, func(t *testing.T) {
			remote := t.TempDir()
			a, ar := folderFixture(t)
			b, br := folderFixture(t)
			writeFolderTest(t, ar, testContent+"courses/pilot/course.json", `{"id":"local-pilot"}`)
			writeFolderTest(t, ar, testContent+"courses/pilot/notes/note.md", "keep")
			configureTest(t, a, remote)
			configureTest(t, b, remote)
			runFolderTest(t, a)
			runFolderTest(t, b)
			manifest := filepath.Join(remote, "devices", a.cfg.DeviceID+".json")
			before, err := os.ReadFile(manifest)
			if err != nil {
				t.Fatal(err)
			}
			blocked := filepath.Join(ar, testContent+"courses/pilot/notes")
			switch blockedKind {
			case "note file":
				blocked = filepath.Join(blocked, "note.md")
				writeFolderTest(t, ar, testContent+"courses/pilot/notes/note.md", "new size forces rehash")
			case "quizzes directory":
				blocked = filepath.Join(ar, testSpace+"quizzes")
			case "sessions directory":
				blocked = filepath.Join(ar, testSpace, "conversations")
			}
			if blockedKind != "note file" {
				if err := os.MkdirAll(blocked, 0700); err != nil {
					t.Fatal(err)
				}
			}
			if err := os.Chmod(blocked, 0000); err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { os.Chmod(blocked, 0700) })
			if blockedKind != "note file" {
				if _, err := os.ReadDir(blocked); err == nil {
					t.Skip("filesystem/user does not enforce directory read permissions")
				}
			} else if f, err := os.Open(blocked); err == nil {
				f.Close()
				t.Skip("filesystem/user does not enforce file read permissions")
			}
			if _, err := a.Sync(context.Background()); err == nil {
				t.Fatal("incomplete scan published as deletions")
			}
			after, err := os.ReadFile(manifest)
			if err != nil || string(before) != string(after) {
				t.Fatal("failed scan changed published manifest", err)
			}
			runFolderTest(t, b)
			assertFolderBytes(t, br, testContent+"courses/pilot/notes/note.md", "keep")
		})
	}
}

func TestFolderTransferBudgetBoundaries(t *testing.T) {
	a := Entry{Hash: strings.Repeat("a", 64), Size: 4 << 30}
	b := Entry{Hash: strings.Repeat("b", 64), Size: 4 << 30}
	entries := map[string]folderEntry{"a": {Entry: a}, "b": {Entry: b}, "alias": {Entry: a, Frontier: []operation{{Entry: a}}}}
	if err := validateFolderTransfer(entries, nil); err != nil {
		t.Fatal("exact budget or shared hash rejected", err)
	}
	entries["extra"] = folderEntry{Entry: Entry{Hash: strings.Repeat("c", 64), Size: 1}}
	if err := validateFolderTransfer(entries, nil); err == nil {
		t.Fatal("one byte beyond budget accepted")
	}
	if err := validateFolderTransfer(entries, map[string]string{"b": b.Hash}); err != nil {
		t.Fatal("already-local object consumed staging budget", err)
	}
	entries["alias"] = folderEntry{Entry: Entry{Hash: a.Hash, Size: 1}}
	if err := validateFolderTransfer(entries, nil); err == nil {
		t.Fatal("hash aliases disagreed on size")
	}
}

func TestFolderRecordMergeBoundsAllVersions(t *testing.T) {
	root, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	a := Entry{Hash: strings.Repeat("a", 64), Size: 20 << 20}
	b := Entry{Hash: strings.Repeat("b", 64), Size: 20 << 20}
	entries := map[string]folderEntry{"library/" + testSpace + "quizzes/q.json": {Entry: a, Frontier: []operation{{Entry: a}, {Entry: b}}}}
	if err := (&Service{}).mergeFolderRecords(context.Background(), &folderStorage{&LocalFolder{root}}, entries, map[string]error{}); err == nil || !strings.Contains(err.Error(), "大小") {
		t.Fatal("oversized merge should stop before opening objects", err)
	}
	if len(entries["library/"+testSpace+"quizzes/q.json"].Frontier) != 2 {
		t.Fatal("oversized merge dropped conflict versions")
	}
}

func TestSharedManifestPathStillValidatesEveryClock(t *testing.T) {
	s, _ := folderFixture(t)
	root, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	storage := &folderStorage{&LocalFolder{root}}
	const name = "library/" + testSpace + "space.json"
	peer := func(id string, n uint64) folderManifest {
		return folderManifest{Device: id, Files: map[string]folderEntry{
			name: {Clock: map[string]uint64{id: n}},
		}}
	}
	for _, invalid := range []uint64{0, math.MaxUint64} {
		peers := []folderManifest{peer("a", 1), peer("b", invalid)}
		_, _, err := s.mergeDeviceManifests(t.Context(), storage, folderMarker{}, peers, false, func(string) bool { return true })
		if err == nil || !strings.Contains(err.Error(), name) {
			t.Fatalf("invalid clock in second replica accepted or wrong path: %v", err)
		}
	}
}

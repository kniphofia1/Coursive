package bootstrap

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/events"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

type moveFixture struct {
	h            *DaemonHost
	base, data   string
	stop         func()
	defaultPlace string
}

func realTemp(t *testing.T) string {
	t.Helper()
	dir, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	return dir
}

// boot starts a host the way Run does, from the saved selection.
func boot(t *testing.T, base string) moveFixture {
	t.Helper()
	data, place := filepath.Join(base, "data"), filepath.Join(base, "home", "Coursive")
	if err := os.MkdirAll(data, 0o700); err != nil {
		t.Fatal(err)
	}
	opts := Options{DataDir: data, DefaultLibrary: place}
	root, err := selectLibrary(t.Context(), opts)
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(t.Context())
	h := &DaemonHost{ctx: ctx, root: root, opts: opts, token: "local-token", bus: events.New(), base: "http://127.0.0.1:0"}
	stopped := false
	stop := func() {
		if !stopped {
			stopped = true
			cancel()
			h.wait.Wait()
			h.slot.Drain()
		}
	}
	t.Cleanup(stop)
	if err := h.start(); err != nil {
		t.Fatal(err)
	}
	return moveFixture{h, base, data, stop, place}
}

func (f moveFixture) disk(t *testing.T, name string) string {
	t.Helper()
	dir := filepath.Join(f.base, name)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	return dir
}

func (f moveFixture) store(t *testing.T) *store.Store {
	t.Helper()
	g, done := f.h.slot.Acquire()
	if g == nil {
		t.Fatal("the library is closed")
	}
	defer done()
	return g.server.St
}

// answer acknowledges the next quiescence, after running edit.
func (f moveFixture) answer(t *testing.T, ready bool, edit func()) {
	go func() {
		for f.h.ctx.Err() == nil {
			f.h.mu.Lock()
			ack := f.h.ack
			if f.h.state.State == "quiescing" && ack != nil {
				f.h.ack = nil
				f.h.mu.Unlock()
				if edit != nil {
					edit()
				}
				ack <- ready
				return
			}
			f.h.mu.Unlock()
			time.Sleep(time.Millisecond)
		}
	}()
}

func writeFile(t *testing.T, name, text string) {
	t.Helper()
	if err := errors.Join(os.MkdirAll(filepath.Dir(name), 0o755), os.WriteFile(name, []byte(text), 0o600)); err != nil {
		t.Fatal(err)
	}
}

func readFile(t *testing.T, name string) string {
	t.Helper()
	b, err := os.ReadFile(name)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func absent(t *testing.T, name string) {
	t.Helper()
	if _, err := os.Lstat(name); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("%s exists: %v", name, err)
	}
}

func seedLibrary(t *testing.T, f moveFixture) {
	t.Helper()
	root := f.h.location()
	writeFile(t, filepath.Join(root, "attachments", "note.md"), "first")
	writeFile(t, filepath.Join(root, "attachments", "old.md"), "removed later")
	if err := f.store(t).PutSettings(t.Context(), map[string]json.RawMessage{"probe": json.RawMessage(`"kept"`)}); err != nil {
		t.Fatal(err)
	}
	if _, err := f.store(t).DB.Exec(`INSERT INTO device.media_bindings(library_id,media_id,path) VALUES('l','inside',?),('l','outside',?)`,
		filepath.Join(root, "attachments", "clip.mp4"), filepath.Join(f.base, "Coursive-other", "clip.mp4")); err != nil {
		t.Fatal(err)
	}
}

func checkLibrary(t *testing.T, f moveFixture, root string) {
	t.Helper()
	if got := f.h.location(); got != root {
		t.Fatalf("library = %s, want %s", got, root)
	}
	kv, err := f.store(t).Settings(t.Context())
	if err != nil || string(kv["probe"]) != `"kept"` {
		t.Fatalf("settings = %v, %v", kv, err)
	}
	for id, want := range map[string]string{"inside": filepath.Join(root, "attachments", "clip.mp4"), "outside": filepath.Join(f.base, "Coursive-other", "clip.mp4")} {
		var got string
		if err := f.store(t).DB.QueryRow(`SELECT path FROM device.media_bindings WHERE media_id=?`, id).Scan(&got); err != nil || got != want {
			t.Fatalf("%s video = %q, %v", id, got, err)
		}
	}
	absent(t, filepath.Join(root, copyMark))
	fields, err := readConfig(t.Context(), f.data)
	if err != nil {
		t.Fatal(err)
	}
	if saved, err := fields.text(fieldLibrary); err != nil || saved != root {
		t.Fatalf("saved library = %q, %v", saved, err)
	}
	for _, name := range []string{fieldMove, fieldMoved} {
		if _, ok := fields[name]; ok {
			t.Fatalf("%s remains after the move", name)
		}
	}
}

func TestLibraryMovesByRenameAndReopens(t *testing.T) {
	f := boot(t, realTemp(t))
	seedLibrary(t, f)
	disk := f.disk(t, "disk")
	id := f.h.status().LibraryID
	f.answer(t, true, nil)
	if _, err := f.h.beginMove(t.Context(), disk); err != nil {
		t.Fatal(err)
	}
	s := waitStatus(t, f.h, "active", 2)
	if s.Error != "" || s.LibraryID != id {
		t.Fatalf("after the move: %+v", s)
	}
	target := filepath.Join(disk, "Coursive")
	checkLibrary(t, f, target)
	absent(t, f.defaultPlace)
	if place, err := f.h.place(t.Context()); err != nil || place.Previous != "" || place.Fixed || place.Missing || place.Folder != target {
		t.Fatalf("place = %+v, %v", place, err)
	}
	f.stop()
	again := boot(t, f.base)
	checkLibrary(t, again, target)
	if again.h.status().LibraryID != id || readFile(t, filepath.Join(target, "attachments", "note.md")) != "first" {
		t.Fatal("a restart opened a different library")
	}
}

func TestLibraryCopyFollowsEditsAndKeepsTheOriginal(t *testing.T) {
	f := boot(t, realTemp(t))
	seedLibrary(t, f)
	source := f.h.location()
	plan, err := f.h.planMove(t.Context(), f.disk(t, "disk"))
	if err != nil || !plan.SameVolume || plan.Needed == 0 || plan.Free == 0 {
		t.Fatalf("plan = %+v, %v", plan, err)
	}
	plan.SameVolume = false
	f.answer(t, true, func() {
		// The first pass has finished. The library is still in use.
		writeFile(t, filepath.Join(source, "attachments", "note.md"), "other")
		writeFile(t, filepath.Join(source, "attachments", "new", "late.md"), "late")
		if err := errors.Join(os.Remove(filepath.Join(source, "attachments", "old.md")), os.Mkdir(filepath.Join(source, "attachments", "old.md"), 0o755)); err != nil {
			t.Error(err)
		}
	})
	f.h.move(plan)
	if s := waitStatus(t, f.h, "active", 2); s.Error != "" {
		t.Fatalf("after the copy: %+v", s)
	}
	checkLibrary(t, f, plan.Folder)
	if got := readFile(t, filepath.Join(plan.Folder, "attachments", "note.md")); got != "other" {
		t.Fatalf("edited note = %q", got)
	}
	if got := readFile(t, filepath.Join(plan.Folder, "attachments", "new", "late.md")); got != "late" {
		t.Fatalf("late note = %q", got)
	}
	if got := readFile(t, filepath.Join(source, "attachments", "note.md")); got != "other" {
		t.Fatalf("original note = %q", got)
	}
	place, err := f.h.place(t.Context())
	if err != nil || place.Previous != source {
		t.Fatalf("place = %+v, %v", place, err)
	}
	if err := f.h.forgetPrevious(t.Context()); err != nil {
		t.Fatal(err)
	}
	if place, err = f.h.place(t.Context()); err != nil || place.Previous != "" || !isFolder(source) {
		t.Fatalf("forgetting the old folder: %+v, %v", place, err)
	}
}

func TestLibraryMoveCancelsWhenAClientCannotSave(t *testing.T) {
	f := boot(t, realTemp(t))
	seedLibrary(t, f)
	source := f.h.location()
	for _, same := range []bool{true, false} {
		plan, err := f.h.planMove(t.Context(), f.disk(t, "disk"))
		if err != nil {
			t.Fatal(err)
		}
		plan.SameVolume = same
		f.answer(t, false, nil)
		f.h.move(plan)
		s := waitStatus(t, f.h, "active", 1)
		if s.Error == "" {
			t.Fatal("a cancelled move reported success")
		}
		checkLibrary(t, f, source)
		absent(t, plan.Folder)
	}
}

func TestLibraryMoveReturnsWhenTheNewFolderDoesNotOpen(t *testing.T) {
	for _, same := range []bool{true, false} {
		f := boot(t, realTemp(t))
		seedLibrary(t, f)
		source := f.h.location()
		plan, err := f.h.planMove(t.Context(), f.disk(t, "disk"))
		if err != nil {
			t.Fatal(err)
		}
		plan.SameVolume = same
		// Every later opening fails, the return to the old folder included.
		f.h.ip = "127.0.0.1"
		blocker := filepath.Join(f.data, "app-desk.json")
		writeFile(t, filepath.Join(blocker, "x"), "")
		f.answer(t, true, nil)
		f.h.set("upgrade", func(s *Status) { s.State, s.Kind = "upgrading", kindMove })
		f.h.move(plan)
		if s := f.h.status(); s.State != "failed" || s.Error == "" {
			t.Fatalf("status = %+v", s)
		}
		if f.h.location() != source || !isFolder(source) {
			t.Fatalf("library = %s", f.h.location())
		}
		absent(t, plan.Folder)
		if err := os.RemoveAll(blocker); err != nil {
			t.Fatal(err)
		}
		if _, err := f.h.begin(""); err != nil {
			t.Fatal(err)
		}
		waitStatus(t, f.h, "active", 2)
		checkLibrary(t, f, source)
		f.stop()
		checkLibrary(t, boot(t, f.base), source)
	}
}

func TestInterruptedLibraryMoveOpensOneCompleteLibrary(t *testing.T) {
	f := boot(t, realTemp(t))
	seedLibrary(t, f)
	source := f.h.location()
	f.stop()
	target := filepath.Join(f.disk(t, "disk"), "Coursive")
	journal := func(move pendingMove) {
		t.Helper()
		if err := f.h.journal(move); err == nil {
			return
		}
		raw, _ := json.Marshal(move)
		if err := editConfig(t.Context(), f.data, func(fields configFields) error { fields[fieldMove] = raw; return nil }); err != nil {
			t.Fatal(err)
		}
	}
	reopen := func(want string) {
		t.Helper()
		next := boot(t, f.base)
		checkLibrary(t, next, want)
		next.stop()
	}

	// Before the rename.
	journal(pendingMove{From: source, To: target})
	reopen(source)
	// After the rename, before the switch.
	journal(pendingMove{From: source, To: target})
	if err := renameFolder(source, target); err != nil {
		t.Fatal(err)
	}
	reopen(target)
	// During a copy.
	journal(pendingMove{From: target, To: source, Copy: "one"})
	copied, err := newLibraryCopy(target, source, "one")
	if err != nil {
		t.Fatal(err)
	}
	if err := copied.pass(t.Context(), true, func(int64, int64) {}); err != nil {
		t.Fatal(err)
	}
	copied.close()
	reopen(target)
	absent(t, source)
	// A folder without this copy's mark is never removed.
	journal(pendingMove{From: target, To: source, Copy: "two"})
	writeFile(t, filepath.Join(source, "mine.txt"), "mine")
	reopen(target)
	if readFile(t, filepath.Join(source, "mine.txt")) != "mine" {
		t.Fatal("recovery removed another folder")
	}
	// After the switch, before the mark is cleared.
	writeFile(t, filepath.Join(target, copyMark), "one")
	reopen(target)
}

func TestMissingLibraryFolderIsNotReplacedByAnEmptyOne(t *testing.T) {
	f := boot(t, realTemp(t))
	seedLibrary(t, f)
	f.answer(t, true, nil)
	disk := f.disk(t, "disk")
	if _, err := f.h.beginMove(t.Context(), disk); err != nil {
		t.Fatal(err)
	}
	waitStatus(t, f.h, "active", 2)
	target := f.h.location()
	f.stop()
	if err := os.Rename(disk, disk+" away"); err != nil {
		t.Fatal(err)
	}
	next := boot(t, f.base)
	if s := next.h.status(); s.State != "failed" || s.Stage != stageMissing {
		t.Fatalf("status = %+v", s)
	}
	absent(t, disk)
	if _, err := next.h.reopen(false); err == nil {
		t.Fatal("a retry opened a missing folder")
	}
	if _, err := next.h.begin(""); err == nil {
		t.Fatal("an import retry opened a missing folder")
	}
	if err := os.Rename(disk+" away", disk); err != nil {
		t.Fatal(err)
	}
	if _, err := next.h.reopen(false); err != nil {
		t.Fatal(err)
	}
	waitStatus(t, next.h, "active", 1)
	checkLibrary(t, next, target)
	next.stop()

	if err := os.Rename(disk, disk+" away"); err != nil {
		t.Fatal(err)
	}
	lost := boot(t, f.base)
	if _, err := lost.h.reopen(true); err != nil {
		t.Fatal(err)
	}
	waitStatus(t, lost.h, "active", 1)
	if lost.h.location() != f.defaultPlace || readFile(t, filepath.Join(disk+" away", "Coursive", "attachments", "note.md")) != "first" {
		t.Fatalf("default library = %s", lost.h.location())
	}
}

func TestLibraryLocationRoutesCheckTheTarget(t *testing.T) {
	f := boot(t, realTemp(t))
	server := httptest.NewServer(f.h.handler())
	defer server.Close()
	call := func(method, path, token string, body any) (int, map[string]any) {
		t.Helper()
		b, _ := json.Marshal(body)
		req, _ := http.NewRequestWithContext(t.Context(), method, server.URL+"/api/upgrade/location"+path, bytes.NewReader(b))
		req.Header.Set("Authorization", "Bearer "+token)
		res, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer res.Body.Close()
		out := map[string]any{}
		json.NewDecoder(res.Body).Decode(&out)
		return res.StatusCode, out
	}
	if code, _ := call("GET", "", "wrong", nil); code != http.StatusUnauthorized {
		t.Fatalf("anonymous read = %d", code)
	}
	full, file, disk := f.disk(t, "full"), filepath.Join(f.base, "file"), f.disk(t, "disk")
	writeFile(t, filepath.Join(full, "Coursive", "other.txt"), "other")
	writeFile(t, file, "")
	for _, folder := range []string{"", "relative", disk + "/child/..", f.h.location(), filepath.Dir(f.h.location()), filepath.Join(f.h.location(), "spaces"), f.data, full, file, filepath.Join(f.base, "absent")} {
		for _, path := range []string{"/check", ""} {
			if code, out := call("POST", path, "local-token", map[string]string{"folder": folder}); code != http.StatusConflict {
				t.Fatalf("folder %q%s = %d %v", folder, path, code, out)
			}
		}
	}
	code, plan := call("POST", "/check", "local-token", map[string]string{"folder": disk})
	if code != http.StatusOK || plan["folder"] != filepath.Join(disk, "Coursive") || plan["same_volume"] != true {
		t.Fatalf("plan = %d %v", code, plan)
	}
	for _, dir := range []string{disk, filepath.Dir(f.h.location())} {
		entries, err := os.ReadDir(dir)
		if err != nil {
			t.Fatal(err)
		}
		for _, e := range entries {
			if strings.HasPrefix(e.Name(), ".coursive-check") || dir == disk {
				t.Fatalf("the check left %s", e.Name())
			}
		}
	}
	if code, place := call("GET", "", "local-token", nil); code != http.StatusOK || place["fixed"] != false || place["folder"] != f.h.location() {
		t.Fatalf("place = %d %v", code, place)
	}
	f.h.opts.Library = f.h.location()
	if code, _ := call("POST", "/check", "local-token", map[string]string{"folder": disk}); code != http.StatusConflict {
		t.Fatalf("a launcher's library was movable: %d", code)
	}
}

func TestLibraryMovesToAnotherVolume(t *testing.T) {
	const other = "/dev/shm"
	if !isFolder(other) {
		t.Skip("no second volume")
	}
	disk, err := os.MkdirTemp(other, "coursive-move-")
	if err != nil {
		t.Skip("the second volume is read-only")
	}
	t.Cleanup(func() { os.RemoveAll(disk) })
	f := boot(t, realTemp(t))
	seedLibrary(t, f)
	source := f.h.location()
	plan, err := f.h.planMove(t.Context(), disk)
	if err != nil {
		t.Fatal(err)
	}
	if plan.SameVolume {
		t.Skip("both folders are on one volume")
	}
	f.answer(t, true, nil)
	if _, err := f.h.beginMove(t.Context(), disk); err != nil {
		t.Fatal(err)
	}
	if s := waitStatus(t, f.h, "active", 2); s.Error != "" {
		t.Fatalf("after the move: %+v", s)
	}
	checkLibrary(t, f, filepath.Join(disk, "Coursive"))
	if place, err := f.h.place(t.Context()); err != nil || place.Previous != source {
		t.Fatalf("place = %+v, %v", place, err)
	}
}

package datasync

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"runtime"
	"strings"
	"testing"
	"testing/synctest"
	"time"
)

func TestFolderIndexScanRejectsLinkedRecords(t *testing.T) {
	root := t.TempDir()
	const index = testSpace + "quizzes"
	writeFolderTest(t, root, index+"/quiz.json", "{}")
	paths, err := folderPaths(root, index, ".json")
	if err != nil || len(paths) != 1 || filepath.Base(paths[0]) != "quiz.json" {
		t.Fatalf("scan regular index: %v %v", paths, err)
	}
	if err := os.Symlink("quiz.json", filepath.Join(root, index, "alias.json")); err != nil {
		if runtime.GOOS == "windows" {
			t.Skipf("creating symlinks requires privileges: %v", err)
		}
		t.Fatal(err)
	}
	if paths, err := folderPaths(root, index, ".json"); err == nil || len(paths) != 0 {
		t.Fatalf("scan accepted an alias: %v %v", paths, err)
	}
}

func folderFixture(t *testing.T) (*Service, string) {
	t.Helper()
	root := t.TempDir()
	initSpace(t, root)
	data := t.TempDir()
	s := &Service{Roots: Roots{Library: root, Data: data}}
	return s, root
}
func writeFolderTest(t *testing.T, root, name, body string) {
	t.Helper()
	p := filepath.Join(root, filepath.FromSlash(name))
	if e := os.MkdirAll(filepath.Dir(p), 0700); e != nil {
		t.Fatal(e)
	}
	if e := os.WriteFile(p, []byte(body), 0600); e != nil {
		t.Fatal(e)
	}
}
func configureTest(t *testing.T, s *Service, folder string) {
	t.Helper()
	_, e := s.Configure(context.Background(), Settings{Kind: "folder", LocalFolder: folder, Media: true, Video: new(true)})
	if e != nil {
		t.Fatal(e)
	}
}
func runFolderTest(t *testing.T, s *Service) Result {
	t.Helper()
	r, e := s.Sync(context.Background())
	if e != nil {
		t.Fatal(e)
	}
	return r
}
func TestFolderProgressAdvancesPastCachedFiles(t *testing.T) {
	exchange := t.TempDir()
	a, root := folderFixture(t)
	b, local := folderFixture(t)
	configureTest(t, a, exchange)
	configureTest(t, b, exchange)
	writeFolderTest(t, local, testContent+"notes/local.md", "cached")
	runFolderTest(t, b)
	writeFolderTest(t, root, testContent+"notes/remote.md", "incoming")
	runFolderTest(t, a)

	var checked, transferring, indexing bool
	b.Publish = func(kind string, _ any) {
		if kind != "sync_progress" {
			return
		}
		if p := b.Status().Progress; p != nil {
			switch p.Step {
			case "检查本地文件":
				checked = p.Done == 2 && p.Total == 2
			case "接收并校验文件":
				transferring = checked
			}
		}
	}
	b.Changed = func(context.Context, RefreshScope) RefreshScope {
		p := b.Status().Progress
		indexing = p != nil && p.Step == "更新资料库索引" && p.Total == 0
		return RefreshScope{}
	}
	runFolderTest(t, b)
	if !transferring || !indexing || b.Status().Progress != nil {
		t.Fatalf("stale progress: checked=%v, receiving=%v, indexing=%v", checked, transferring, indexing)
	}
}

func TestFolderSlowIndexCanFinishBeforeStateMerge(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		exchange := t.TempDir()
		a, root := folderFixture(t)
		b, _ := folderFixture(t)
		configureTest(t, a, exchange)
		configureTest(t, b, exchange)
		writeFolderTest(t, root, testContent+"courses/pilot/course.json", `{"id":"pilot"}`)
		a.LearningState = func(context.Context) ([]byte, error) { return []byte(`{"user":{}}`), nil }
		runFolderTest(t, a)

		var indexed, merged bool
		b.Changed = func(ctx context.Context, scope RefreshScope) RefreshScope {
			time.Sleep(90 * time.Second)
			if ctx.Err() != nil {
				return scope
			}
			indexed = scope.Library
			return RefreshScope{}
		}
		b.MergeLearningState = func(context.Context, []byte) (bool, error) {
			if !indexed {
				t.Fatal("state merged before the library was ready")
			}
			merged = true
			return false, nil
		}
		if result := runFolderTest(t, b); result.Partial || !merged || result.Downloaded != 1 {
			t.Fatalf("slow import did not complete: %+v, merged=%v", result, merged)
		}
	})
}

func TestFolderCancellationBoundsActiveIndexCleanup(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		exchange := t.TempDir()
		a, root := folderFixture(t)
		b, _ := folderFixture(t)
		configureTest(t, a, exchange)
		configureTest(t, b, exchange)
		writeFolderTest(t, root, testContent+"notes/new.md", "incoming")
		runFolderTest(t, a)

		ctx, cancel := context.WithCancel(t.Context())
		defer cancel()
		b.Changed = func(refresh context.Context, scope RefreshScope) RefreshScope {
			cancel()
			time.Sleep(time.Second)
			if refresh.Err() != nil {
				t.Fatal("cancellation hid the installed file immediately")
			}
			time.Sleep(30 * time.Second)
			if refresh.Err() == nil {
				t.Fatal("index kept the long import budget after cancellation")
			}
			return scope
		}
		if result, err := b.Sync(ctx); err != context.Canceled || !result.Partial {
			t.Fatalf("canceled import: %+v, %v", result, err)
		}
	})
}

func TestFolderRestartDuringIndexRetriesInstalledFiles(t *testing.T) {
	exchange := t.TempDir()
	a, root := folderFixture(t)
	b, _ := folderFixture(t)
	configureTest(t, a, exchange)
	writeFolderTest(t, root, testContent+"courses/pilot/course.json", `{"id":"pilot"}`)
	runFolderTest(t, a)
	if _, err := b.Configure(t.Context(), Settings{Kind: "folder", LocalFolder: exchange, Auto: true}); err != nil {
		t.Fatal(err)
	}
	b.Changed = func(context.Context, RefreshScope) RefreshScope { panic("interrupted index") }
	if first, err := b.Resume(t.Context()); err == nil || !first.Partial {
		t.Fatalf("interrupted refresh reported success: %+v, %v", first, err)
	}
	var indexed bool
	restarted := &Service{Roots: b.Roots, Changed: func(_ context.Context, scope RefreshScope) RefreshScope {
		indexed = scope.Library
		return RefreshScope{}
	}}
	if retry := runFolderTest(t, restarted); retry.Partial || retry.Downloaded != 0 || !indexed {
		t.Fatalf("lost pending refresh: %+v, indexed=%v", retry, indexed)
	}
}

func TestFolderSyncPreservesCourseAndConcurrentEdits(t *testing.T) {
	ctx := context.Background()
	remote := t.TempDir()
	a, ar := folderFixture(t)
	b, br := folderFixture(t)
	writeFolderTest(t, ar, testContent+"courses/速成/course.json", `{"id":"local-pilot","title":"速成"}`)
	writeFolderTest(t, ar, testContent+"courses/速成/video.mp4", "video")
	writeFolderTest(t, ar, testContent+"courses/速成/note.md", "initial")
	writeFolderTest(t, ar, testContent+"courses/别的课/course.json", `{"id":"other"}`)
	writeFolderTest(t, a.Roots.Data, "seal.key", "never exported")
	configureTest(t, a, remote)
	configureTest(t, b, remote)
	runFolderTest(t, a)
	runFolderTest(t, b)
	if got, e := os.ReadFile(filepath.Join(br, testContent+"courses/速成/video.mp4")); e != nil || string(got) != "video" {
		t.Fatalf("media %q %v", got, e)
	}
	if _, e := os.Stat(filepath.Join(br, testContent+"courses/别的课")); e != nil {
		t.Fatal("new course missing")
	}
	runFolderTest(t, a)
	writeFolderTest(t, ar, testContent+"courses/速成/note.md", "edited a")
	writeFolderTest(t, br, testContent+"courses/速成/note.md", "edited b")
	runFolderTest(t, a)
	runFolderTest(t, b)
	runFolderTest(t, a)
	aa, _ := os.ReadFile(filepath.Join(ar, testContent+"courses/速成/note.md"))
	bb, _ := os.ReadFile(filepath.Join(br, testContent+"courses/速成/note.md"))
	if string(aa) != string(bb) {
		t.Fatal("did not converge")
	}
	os.Remove(filepath.Join(ar, testContent+"courses/速成/video.mp4"))
	runFolderTest(t, a)
	runFolderTest(t, b)
	if _, e := os.Stat(filepath.Join(br, testContent+"courses/速成/video.mp4")); !os.IsNotExist(e) {
		t.Fatal("deletion did not propagate")
	}
	// No model, credential or index files appear in published logical paths.
	devices, _ := os.ReadDir(filepath.Join(remote, "devices"))
	for _, d := range devices {
		raw, _ := os.ReadFile(filepath.Join(remote, "devices", d.Name()))
		if strings.Contains(string(raw), "seal.key") || strings.Contains(string(raw), "library.db") {
			t.Fatal("private data published")
		}
	}
	_, _ = ctx, br
}
func TestFolderIncompleteObjectsLeaveWorkingFilesIntact(t *testing.T) {
	remote := t.TempDir()
	a, ar := folderFixture(t)
	b, br := folderFixture(t)
	writeFolderTest(t, ar, testContent+"courses/test/course.json", `{"id":"local-pilot"}`)
	writeFolderTest(t, ar, testContent+"courses/test/note.md", "one")
	configureTest(t, a, remote)
	configureTest(t, b, remote)
	runFolderTest(t, a)
	runFolderTest(t, b)
	writeFolderTest(t, ar, testContent+"courses/test/note.md", "two")
	runFolderTest(t, a)
	h, _ := hashFile(filepath.Join(ar, testContent+"courses/test/note.md"))
	object := filepath.Join(remote, "objects", h)
	writeFolderTest(t, ar, testContent+"courses/test/healthy.md", "arrived")
	runFolderTest(t, a)
	for _, missing := range []bool{true, false} {
		if missing {
			if err := os.Remove(object); err != nil {
				t.Fatal(err)
			}
		} else {
			writeFolderTest(t, remote, "objects/"+h, "bad")
		}
		res, err := b.Sync(t.Context())
		if missing {
			if err != nil || !res.Partial || res.Waiting != 1 || res.Phase != "waiting" || len(res.Errors) != 0 {
				t.Fatal(res, err)
			}
		} else if err == nil || !res.Partial || !strings.Contains(err.Error(), testContent+"courses/test/note.md") || !strings.Contains(err.Error(), hashPrefix(h)) {
			t.Fatal(res, err)
		}
		for file, want := range map[string]string{"note.md": "one", "healthy.md": "arrived"} {
			raw, err := os.ReadFile(filepath.Join(br, testContent+"courses/test", file))
			if err != nil || string(raw) != want {
				t.Fatal(file, string(raw), err)
			}
		}
		raw, err := os.ReadFile(filepath.Join(remote, "devices", b.DeviceID()+".json"))
		var manifest folderManifest
		if err != nil || json.Unmarshal(raw, &manifest) != nil || manifest.Files["library/"+testContent+"courses/test/note.md"].Hash == h || manifest.Files["library/"+testContent+"courses/test/healthy.md"].Hash == "" {
			t.Fatal("wrong receiver manifest", string(raw), err)
		}
		if b.cfg.Base["library/"+testContent+"courses/test/note.md"].Hash == h {
			t.Fatal("acknowledged unavailable object")
		}
		if runFolderTest(t, a).Uploaded != 1 {
			t.Fatal("unchanged source did not repair the object")
		}
		raw, err = os.ReadFile(object)
		if err != nil || string(raw) != "two" {
			t.Fatal(string(raw), err)
		}
	}
	runFolderTest(t, b)
	v, _ := os.ReadFile(filepath.Join(br, testContent+"courses/test/note.md"))
	if string(v) != "two" {
		t.Fatal("retry did not finish")
	}
}
func TestFolderRejectsUnknownVersionsAndSymlinkTarget(t *testing.T) {
	remote := t.TempDir()
	a, ar := folderFixture(t)
	writeFolderTest(t, ar, testContent+"courses/test/course.json", `{"id":"local-pilot"}`)
	configureTest(t, a, remote)
	runFolderTest(t, a)
	b, br := folderFixture(t)
	configureTest(t, b, remote)
	outside := t.TempDir()
	os.MkdirAll(filepath.Join(br, testContent+"courses"), 0700)
	os.Symlink(outside, filepath.Join(br, testContent+"courses/test"))
	if _, e := b.Sync(context.Background()); e == nil {
		t.Fatal("followed local symlink")
	}
	raw, _ := os.ReadFile(filepath.Join(remote, "library.json"))
	var m map[string]any
	json.Unmarshal(raw, &m)
	m["version"] = 99
	raw, _ = json.Marshal(m)
	os.WriteFile(filepath.Join(remote, "library.json"), raw, 0600)
	if _, e := a.Sync(context.Background()); e == nil {
		t.Fatal("accepted new format")
	}
}

func TestRecordMergeKeepsBothAttemptsAndRejectsChangedIDs(t *testing.T) {
	rows, ok := mergeIdentified([][]json.RawMessage{{json.RawMessage(`{"id":"a","v":1}`)}, {json.RawMessage(`{"id":"a","v":1}`), json.RawMessage(`{"id":"b","v":2}`)}})
	if !ok || len(rows) != 2 {
		t.Fatal("lost unique records")
	}
	_, ok = mergeIdentified([][]json.RawMessage{{json.RawMessage(`{"id":"a","v":1}`)}, {json.RawMessage(`{"id":"a","v":2}`)}})
	if ok {
		t.Fatal("silently replaced conflicting record")
	}
}

func TestFolderRejectsOutOfScopeIndexBeforeApplyingFiles(t *testing.T) {
	remote := t.TempDir()
	a, ar := folderFixture(t)
	b, br := folderFixture(t)
	writeFolderTest(t, ar, testContent+"courses/pilot/course.json", `{"id":"local-pilot"}`)
	writeFolderTest(t, ar, testBoard+"/canvas.json", `{"canvasId":"lecture","spaceId":"other"}`)
	configureTest(t, a, remote)
	configureTest(t, b, remote)
	if _, err := a.Sync(context.Background()); err == nil {
		t.Fatal("published a canvas with the wrong space ID")
	}
	if _, err := os.Stat(filepath.Join(br, testContent+"courses/pilot/course.json")); !os.IsNotExist(err) {
		t.Fatal("partial import before scope validation")
	}
}

func webdavFolderService(t *testing.T, seal func(string) (string, error), unseal func(string) (string, error)) (*Service, string) {
	t.Helper()
	s, root := folderFixture(t)
	s.Seal, s.Unseal = seal, unseal
	return s, root
}

func TestFolderSyncOverWebDAV(t *testing.T) {
	ctx := context.Background()
	srv := davServer(t)
	seal := func(s string) (string, error) { return "sealed:" + s, nil }
	unseal := func(s string) (string, error) { return strings.TrimPrefix(s, "sealed:"), nil }
	a, ar := webdavFolderService(t, seal, unseal)
	b, br := webdavFolderService(t, seal, unseal)
	writeFolderTest(t, ar, testContent+"courses/速成/course.json", `{"id":"local-pilot","title":"速成"}`)
	writeFolderTest(t, ar, testContent+"courses/速成/note.md", "hello")
	writeFolderTest(t, ar, testContent+"courses/别的课/course.json", `{"id":"other"}`)
	pass := "secret"
	for _, d := range []*Service{a, b} {
		if _, e := d.Configure(ctx, Settings{
			Kind: "folder", URL: srv.URL + "/dav/", User: "me", Pass: &pass,
			Folder: "Coursive", Media: true,
		}); e != nil {
			t.Fatal(e)
		}
	}
	st := a.Status()
	if st.Kind != "webdav" || st.URL == "" || !st.Configured || !st.HasPassword || st.Folder != "Coursive" {
		t.Fatalf("status %+v", st)
	}
	runFolderTest(t, a)
	r := runFolderTest(t, b)
	if r.Downloaded == 0 {
		t.Fatalf("nothing downloaded: %+v", r)
	}
	if got, e := os.ReadFile(filepath.Join(br, testContent+"courses/速成/note.md")); e != nil || string(got) != "hello" {
		t.Fatalf("note %q %v", got, e)
	}
	if _, e := os.Stat(filepath.Join(br, testContent+"courses/别的课")); e != nil {
		t.Fatal("new course missing")
	}
	// A second device edit must come back to the first over the same account.
	writeFolderTest(t, br, testContent+"courses/速成/note.md", "from b")
	runFolderTest(t, b)
	runFolderTest(t, a)
	if got, e := os.ReadFile(filepath.Join(ar, testContent+"courses/速成/note.md")); e != nil || string(got) != "from b" {
		t.Fatalf("round trip %q %v", got, e)
	}
}

func TestFolderSyncRejectsBadWebDAVAccount(t *testing.T) {
	ctx := context.Background()
	srv := davServer(t)
	seal := func(s string) (string, error) { return "sealed:" + s, nil }
	unseal := func(s string) (string, error) { return strings.TrimPrefix(s, "sealed:"), nil }
	s, _ := webdavFolderService(t, seal, unseal)
	bad := "wrong"
	_, e := s.Configure(ctx, Settings{
		Kind: "folder", URL: srv.URL + "/dav/", User: "me", Pass: &bad,
		Folder: "Coursive",
	})
	if e == nil || !strings.Contains(e.Error(), "账号或应用密码不正确") {
		t.Fatalf("bad account accepted: %v", e)
	}
	if s.Status().Configured {
		t.Fatal("failed configuration was saved")
	}
}

func TestFolderVideoCanBeExcludedWithoutDeletingEitherReplica(t *testing.T) {
	ctx := context.Background()
	remote := t.TempDir()
	a, ar := folderFixture(t)
	b, br := folderFixture(t)
	const dir = testContent + "courses/study/"
	for file, data := range map[string]string{"course.json": `{"id":"local-pilot","title":"Study"}`, "day/video.mp4": "first video", "day/transcript.srt": "captions", "day/slides.pptx": "slides", "day/canvas.json": "canvas", "day/audio.m4a": "audio"} {
		writeFolderTest(t, ar, dir+file, data)
	}
	configureTest(t, a, remote)
	setVideo := func(on bool) Settings {
		t.Helper()
		in := Settings{Kind: "folder", LocalFolder: remote, Media: true, Video: &on}
		s, err := b.Configure(ctx, in)
		if err != nil || s.Video == nil || *s.Video != on {
			t.Fatal("video setting", s, err)
		}
		return in
	}
	runFolderTest(t, a)
	setVideo(false)
	runFolderTest(t, b)
	video := filepath.Join(br, dir, "day/video.mp4")
	if _, err := os.Stat(video); !os.IsNotExist(err) {
		t.Fatal("received excluded recording", err)
	}
	for _, file := range []string{"transcript.srt", "slides.pptx", "canvas.json", "audio.m4a"} {
		if _, err := os.Stat(filepath.Join(br, dir, "day", file)); err != nil {
			t.Fatal(file, err)
		}
	}
	setVideo(true)
	runFolderTest(t, b)
	setVideo(false)
	writeFolderTest(t, ar, dir+"day/video.mp4", "updated recording")
	runFolderTest(t, a)
	runFolderTest(t, b)
	read := func(name string) string {
		t.Helper()
		v, e := os.ReadFile(name)
		if e != nil {
			t.Fatal(e)
		}
		return string(v)
	}
	if read(video) != "first video" || read(filepath.Join(ar, dir, "day/video.mp4")) != "updated recording" {
		t.Fatal("excluded video changed")
	}
	setVideo(true)
	runFolderTest(t, b)
	if read(video) != "updated recording" {
		t.Fatal("did not resume from previous baseline")
	}
}

func TestFolderAudioAndVideoSelection(t *testing.T) {
	for _, video := range []*bool{nil, new(false), new(true)} {
		for path, want := range map[string]bool{"note.md": true, "audio.m4a": true, "recording.mp4": video != nil && *video, "other.AVI": video != nil && *video} {
			if includeSyncFile(path, video) != want {
				t.Errorf("%s: want %v", path, want)
			}
		}
	}
}

func TestFolderVideoOptOutAcrossDeleteEditAndResume(t *testing.T) {
	remote := t.TempDir()
	a, ar := folderFixture(t)
	b, br := folderFixture(t)
	const dir = testContent + "courses/study/"
	writeFolderTest(t, ar, dir+"course.json", `{"id":"local-pilot","title":"Study"}`)
	for _, file := range []string{"removed.mp4", "edited.mp4"} {
		writeFolderTest(t, ar, dir+file, "original")
	}
	configureTest(t, a, remote)
	configureTest(t, b, remote)
	runFolderTest(t, a)
	runFolderTest(t, b)
	video := func(on bool) {
		t.Helper()
		_, err := b.Configure(t.Context(), Settings{Kind: "folder", LocalFolder: remote, Media: true, Video: &on})
		if err != nil {
			t.Fatal(err)
		}
	}
	read := func(path string) string {
		t.Helper()
		b, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		return string(b)
	}
	video(false)
	if err := os.Remove(filepath.Join(ar, dir, "removed.mp4")); err != nil {
		t.Fatal(err)
	}
	writeFolderTest(t, ar, dir+"edited.mp4", "remote edit")
	writeFolderTest(t, ar, dir+"note.md", "still synced")
	writeFolderTest(t, br, dir+"edited.mp4", "local edit")
	writeFolderTest(t, br, dir+"new.mp4", "local new")
	runFolderTest(t, a)
	runFolderTest(t, b)
	runFolderTest(t, a)
	for path, want := range map[string]string{"removed.mp4": "original", "edited.mp4": "local edit", "new.mp4": "local new", "note.md": "still synced"} {
		if got := read(filepath.Join(br, dir, path)); got != want {
			t.Fatal(path, got)
		}
	}
	if _, err := os.Stat(filepath.Join(ar, dir, "new.mp4")); !os.IsNotExist(err) {
		t.Fatal("excluded addition was published", err)
	}
	if got := read(filepath.Join(ar, dir, "edited.mp4")); got != "remote edit" {
		t.Fatal(got)
	}
	bases, err := filepath.Glob(filepath.Join(b.Roots.Data, "library-base-*.json"))
	if err != nil || len(bases) != 1 {
		t.Fatal(bases, err)
	}
	var disk folderBase
	if err = json.Unmarshal([]byte(read(bases[0])), &disk); err != nil {
		t.Fatal(err)
	}
	entries := map[string]Entry{}
	for p, v := range disk.Files {
		entries[p] = v.Entry
	}
	if !reflect.DeepEqual(entries, b.cfg.Base) || b.Status().Files != len(entries) || entries["library/"+dir+"removed.mp4"].Hash == "" {
		t.Fatal("excluded baseline differs", entries, b.cfg.Base)
	}
	video(true)
	runFolderTest(t, b)
	runFolderTest(t, a)
	runFolderTest(t, b)
	for _, root := range []string{ar, br} {
		if _, err := os.Stat(filepath.Join(root, dir, "removed.mp4")); !os.IsNotExist(err) {
			t.Fatal("deletion did not resume", err)
		}
		if got := read(filepath.Join(root, dir, "new.mp4")); got != "local new" {
			t.Fatal(got)
		}
	}
	recoveryPath := func(root, folder, file, content string) string {
		sum := sha256.Sum256([]byte(content))
		return filepath.Join(root, folder, fmt.Sprintf("folder-%x", sum[:6]), "library", dir, file)
	}
	if got := read(recoveryPath(br, TrashDir, "removed.mp4", "original")); got != "original" {
		t.Fatal(got)
	}
	winner := read(filepath.Join(br, dir, "edited.mp4"))
	if winner != read(filepath.Join(ar, dir, "edited.mp4")) {
		t.Fatal("edit did not converge")
	}
	if winner != "local edit" && winner != "remote edit" {
		t.Fatal(winner)
	}
	for _, root := range []string{ar, br} {
		if _, err := os.Stat(filepath.Join(root, ConflictDir)); !os.IsNotExist(err) {
			t.Fatal("unexpected conflict directory", err)
		}
	}
}

func TestFolderVideoDefaultsAndStoredSettings(t *testing.T) {
	s, _ := folderFixture(t)
	in := Settings{Kind: "folder", LocalFolder: t.TempDir(), Media: true}
	for _, want := range []bool{false, true, false} {
		got, err := s.Configure(t.Context(), in)
		if err != nil || got.Video == nil || *got.Video != want {
			t.Fatalf("settings: %+v %v", got, err)
		}
		s = &Service{Roots: s.Roots}
		if *s.folderVideo(nil) != want {
			t.Fatalf("lost saved video %v", want)
		}
		in.Video = new(!want)
	}
	s.mu.Lock()
	s.cfg.Media = true
	s.cfg.Video = nil
	s.mu.Unlock()
	if !*s.folderVideo(nil) || *s.folderVideo(new(false)) {
		t.Fatal("legacy media or explicit opt-out lost")
	}
}

func TestHashedTombstoneWithoutLocalFile(t *testing.T) {
	remote := t.TempDir()
	a, ar := folderFixture(t)
	b, br := folderFixture(t)
	writeFolderTest(t, ar, testContent+"notes/lost.md", "initial")
	configureTest(t, a, remote)
	configureTest(t, b, remote)
	runFolderTest(t, a)
	const path = "library/" + testContent + "notes/lost.md"
	editFolderManifest(t, remote, a.DeviceID(), func(m *folderManifest) {
		old := m.Files[path]
		old.Deleted = old.MTime + 1
		old.Clock[a.DeviceID()]++
		m.Files[path] = old
	})
	for range 2 {
		runFolderTest(t, b)
		if b.cfg.Base[path].Deleted == 0 || b.cfg.Base[path].Hash == "" {
			t.Fatal(b.cfg.Base[path])
		}
		if _, err := os.Stat(filepath.Join(br, TrashDir)); !os.IsNotExist(err) {
			t.Fatal("created trash for absent file", err)
		}
	}
}

func TestEmptyMountCannotPublishLibraryDeletion(t *testing.T) {
	remote := t.TempDir()
	a, ar := folderFixture(t)
	writeFolderTest(t, ar, testContent+"notes/item.md", "saved")
	configureTest(t, a, remote)
	runFolderTest(t, a)
	file := filepath.Join(remote, "devices", a.DeviceID()+".json")
	before, err := os.ReadFile(file)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.RemoveAll(filepath.Join(ar, "spaces")); err != nil {
		t.Fatal(err)
	}
	writeFolderTest(t, a.Roots.Data, "agent/usage.jsonl", "{}")
	if _, err := a.Sync(t.Context()); err == nil || !strings.Contains(err.Error(), "已阻止发布批量删除") {
		t.Fatal(err)
	}
	after, err := os.ReadFile(file)
	if err != nil || string(after) != string(before) {
		t.Fatal("published tombstones", err)
	}
}

func TestAutomaticSyncReportsPanicsAndAllowsRetry(t *testing.T) {
	s, _ := folderFixture(t)
	remote := t.TempDir()
	configureTest(t, s, remote)
	peer, root := folderFixture(t)
	configureTest(t, peer, remote)
	if _, err := s.SetAuto(true); err != nil {
		t.Fatal(err)
	}
	writeFolderTest(t, root, testContent+"notes/note.md", "retry")
	runFolderTest(t, peer)
	s.ApplyFiles = func(func() error) error { panic("bad input") }
	s.runAutomaticSync(t.Context(), nil)
	st := s.Status()
	if st.Running || st.Last == nil || st.Last.Error == "" || !st.Last.Partial {
		t.Fatal(st)
	}
	s.ApplyFiles = nil
	s.runAutomaticSync(t.Context(), nil)
	if s.Status().Last.Error != "" {
		t.Fatal(s.Status().Last)
	}
}

func TestMissingSpaceIndexBlocksOrphanedMaterial(t *testing.T) {
	remote := t.TempDir()
	a, ar := folderFixture(t)
	b, br := folderFixture(t)
	configureTest(t, a, remote)
	configureTest(t, b, remote)
	writeTestBoard(t, ar)
	writeFolderTest(t, ar, testBoard+"/study-assets/new.pdf", "incoming")
	runFolderTest(t, a)
	h, e := hashFile(filepath.Join(ar, testBoard, "canvas.json"))
	if e != nil {
		t.Fatal(e)
	}
	if e = os.Remove(filepath.Join(remote, "objects", h)); e != nil {
		t.Fatal(e)
	}
	if result, err := b.Sync(t.Context()); err != nil || !result.Partial || result.Waiting != 1 || result.Phase != "waiting" || result.Downloaded != 0 || len(b.cfg.Base) != 0 {
		t.Fatal("unresolved parent did not pause the transfer", result, err)
	}
	if _, e = os.Stat(filepath.Join(br, testBoard, "study-assets/new.pdf")); !os.IsNotExist(e) {
		t.Fatal("partial installation")
	}
	runFolderTest(t, a)
	if r := runFolderTest(t, b); r.Downloaded != 2 {
		t.Fatal(r)
	}
}

// A tablet without the recording must still get corrected, seekable subtitles.
// Editing notes while offline must not imply deletion of the source recording.
func TestPortableLibraryTranscriptWithoutLocalVideo(t *testing.T) {
	exchange := t.TempDir()
	desktop, source := folderFixture(t)
	tablet, copyRoot := folderFixture(t)
	const dir = testContent + "courses/study/day/"
	const original = "1\n00:00:01,250 --> 00:00:04,500\n初稿\n"
	const corrected = "1\n00:00:01,275 --> 00:00:04,500\n修订\n"
	writeFolderTest(t, source, testContent+"courses/study/course.json", `{"id":"local-pilot","title":"Study"}`)
	writeFolderTest(t, source, dir+"video.mp4", "recording")
	writeFolderTest(t, source, dir+"transcript.srt", original)
	configureTest(t, desktop, exchange)
	runFolderTest(t, desktop)
	if _, err := tablet.Configure(t.Context(), Settings{Kind: "folder", LocalFolder: exchange, Media: true, Video: new(false)}); err != nil {
		t.Fatal(err)
	}
	check := func(root, name, want string) {
		t.Helper()
		got, err := os.ReadFile(filepath.Join(root, dir, name))
		if err != nil || string(got) != want {
			t.Fatalf("%s = %q, %v, want %q", name, got, err, want)
		}
	}
	runFolderTest(t, tablet)
	check(copyRoot, "transcript.srt", original)
	writeFolderTest(t, copyRoot, dir+"note.md", "00:01.275")
	writeFolderTest(t, source, dir+"transcript.srt", corrected)
	runFolderTest(t, desktop)
	runFolderTest(t, tablet)
	runFolderTest(t, desktop)
	check(copyRoot, "transcript.srt", corrected)
	check(source, "video.mp4", "recording")
	check(source, "note.md", "00:01.275")
	if _, err := os.Stat(filepath.Join(copyRoot, dir, "video.mp4")); !os.IsNotExist(err) {
		t.Fatalf("tablet expected no local video, stat error = %v", err)
	}
}

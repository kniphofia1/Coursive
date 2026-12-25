package library

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"image"
	"image/color"
	"image/png"
	"os"
	"path"
	"strings"
	"testing"

	boardpkg "github.com/walkerkiller/coursive/daemon/internal/canvas"

	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func snapshotPNG(t *testing.T) []byte {
	t.Helper()
	img := image.NewNRGBA(image.Rect(0, 0, 24, 16))
	img.Set(1, 1, color.NRGBA{R: 255, A: 255})
	var b bytes.Buffer
	if e := png.Encode(&b, img); e != nil {
		t.Fatal(e)
	}
	return b.Bytes()
}

func TestSnapshotImmutabilityAndConversationV2(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := context.Background()
	pngBytes := snapshotPNG(t)
	canvas, err := l.CanvasForLecture(ctx, "one")
	if err != nil {
		t.Fatal(err)
	}
	selection := boardpkg.StudySnapshotSelection{Bounds: []float64{10, 20, 240, 160}, Sources: []boardpkg.StudyAnchor{{WorkspaceID: canvas, ID: "a", ObjectID: "old-card"}, {WorkspaceID: canvas, ID: "b", ObjectID: "second-card"}}}
	a, e := l.SaveStudyAttachment(ctx, "one", bytes.NewReader(pngBytes), selection)
	if e != nil {
		t.Fatal(e)
	}
	if a.Width != 24 || a.Height != 16 || a.SHA256 != boardpkg.StudyHash(string(pngBytes)) || len(a.Selection.Sources) != 2 {
		t.Fatal(a)
	}
	for _, bad := range [][]byte{[]byte("not PNG"), append(pngBytes, make([]byte, boardpkg.StudyAttachmentLimit)...)} {
		if _, e := l.SaveStudyAttachment(ctx, "one", bytes.NewReader(bad), selection); e == nil {
			t.Fatal("invalid image accepted")
		}
	}
	c, e := l.StudyConversation(ctx, "one", "test", nil)
	if e != nil {
		t.Fatal(e)
	}
	c.Draft = "legacy"
	c, e = l.StudyConversation(ctx, "one", "test", &c)
	if e != nil {
		t.Fatal(e)
	}
	lec, _ := l.Store.Lecture(ctx, "one")
	_, location, _ := l.Native.Snapshot().Conversation(lectureBoard(t, l, lec.ID), "test")
	original, _ := os.ReadFile(l.Abs(location + "/tree.json"))
	c.Version = 2
	c.ContextScope = "course"
	c.DraftAttachments = []boardpkg.StudyAttachment{a}
	c, e = l.StudyConversation(ctx, "one", "test", &c)
	if e != nil {
		t.Fatal(e)
	}
	backup, e := os.ReadFile(l.Abs(location + "/tree.pre-v2.json"))
	if e != nil || !bytes.Equal(backup, original) {
		t.Fatal("backup", e)
	}
	c.DraftAttachments = nil
	c.Turns = []boardpkg.StudyTurn{{ID: "turn", Question: "q", State: "done", ContextScope: "course", Attachments: []boardpkg.StudyAttachment{a}}}
	c, e = l.StudyConversation(ctx, "one", "test", &c)
	if e != nil {
		t.Fatal(e)
	}
	reopened, e := l.StudyConversation(ctx, "one", "test", nil)
	if e != nil || reopened.Turns[0].Attachments[0].SHA256 != a.SHA256 {
		t.Fatal(reopened, e)
	}
	_, actual, e := l.StudyAttachment(ctx, "one", a.ID)
	if e != nil || !bytes.Equal(actual, pngBytes) {
		t.Fatal("pixels changed", e)
	}
	c.Version = 1
	if _, e = l.StudyConversation(ctx, "one", "test", &c); !errors.Is(e, boardpkg.ErrStudyInvalid) {
		t.Fatal("downgrade", e)
	}
	c.Version = 2
	c.Turns[0].Attachments[0].Width++
	if _, e = l.StudyConversation(ctx, "one", "test", &c); e == nil {
		t.Fatal("forged metadata accepted")
	}
	if _, _, e = l.StudyAttachment(ctx, "one", "../escape"); e == nil {
		t.Fatal("traversal")
	}
	_ = os.WriteFile(l.Abs(a.Resource), []byte("changed"), 0600)
	if _, _, e = l.StudyAttachment(ctx, "one", a.ID); !errors.Is(e, boardpkg.ErrStudyConflict) {
		t.Fatal("corrupt hash", e)
	}
}

func TestCourseEvidenceIsolationUnicodeAndChange(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := context.Background()
	lec, _ := l.Store.Lecture(ctx, "one")
	rel := lec.Dir + "/material.txt"
	body := "A😀计算机缓存证据\n末尾"
	if e := os.WriteFile(l.Abs(rel), []byte(body), 0600); e != nil {
		t.Fatal(e)
	}
	hits, e := l.SearchStudyCourseSources(ctx, "one", "缓存")
	if e != nil || len(hits) == 0 {
		t.Fatal(hits, e)
	}
	source := boardpkg.StudyCourseSource{Path: rel}
	out, e := l.ReadStudyCourseSource(ctx, "one", boardpkg.StudySourceRead{Source: source, Offset: 1, Limit: 5})
	if e != nil || out.Text != "😀计算机" || out.OffsetUnit != "utf16" || out.NextOffset != 6 || out.Page != 0 {
		t.Fatal(out, e)
	}
	if _, e = l.ReadStudyCourseSource(ctx, "one", boardpkg.StudySourceRead{Source: source, Offset: 2, Limit: 1}); !errors.Is(e, boardpkg.ErrStudyInvalid) {
		t.Fatal("split surrogate accepted", e)
	}
	if _, e = l.ResolveStudyCourseSource(ctx, "one", boardpkg.StudySourceRead{Source: out}); e != nil {
		t.Fatal(e)
	}
	// Saved citations retain the verified identity/range; text is fetched again.
	ref := out
	ref.Text = ""
	ref.Snippet = ""
	result, _ := json.Marshal(map[string]any{"citations": []any{map[string]any{"id": "e1", "number": 1, "label": "source", "source": ref}}})
	c, _ := l.StudyConversation(ctx, "one", "citation-history", nil)
	c.Version = 2
	c.Turns = []boardpkg.StudyTurn{{ID: "answer", Question: "q", State: "done", Result: result}}
	if _, e = l.StudyConversation(ctx, "one", c.ID, &c); e != nil {
		t.Fatal("compact citation save", e)
	}
	resolved, e := l.ResolveStudyCourseSource(ctx, "one", boardpkg.StudySourceRead{Source: ref})
	if e != nil || resolved.Text != out.Text {
		t.Fatal("compact citation resolve", resolved, e)
	}
	if e = l.Store.UpsertCourse(ctx, store.Course{ID: "other", Title: "other"}); e != nil {
		t.Fatal(e)
	}
	_ = l.Store.UpsertLectures(ctx, []store.Lecture{{ID: "two", CourseID: "other", Title: "second"}})
	_, _, _, _ = l.EnsureLecture(ctx, "two")
	if _, e = l.ReadStudyCourseSource(ctx, "two", boardpkg.StudySourceRead{Source: source}); e == nil {
		t.Fatal("cross course")
	}
	if _, _, e = l.StudyAttachment(ctx, "two", "missing"); e == nil {
		t.Fatal("cross lecture snapshot")
	}
	if e = os.WriteFile(l.Abs(rel), []byte(body+"changed"), 0600); e != nil {
		t.Fatal(e)
	}
	if _, e = l.ResolveStudyCourseSource(ctx, "one", boardpkg.StudySourceRead{Source: out}); !errors.Is(e, boardpkg.ErrStudyConflict) {
		t.Fatal("stale evidence", e)
	}
	if e = os.Remove(l.Abs(rel)); e != nil {
		t.Fatal(e)
	}
	if _, e = l.ResolveStudyCourseSource(ctx, "one", boardpkg.StudySourceRead{Source: out}); e == nil {
		t.Fatal("deleted evidence")
	}
}

func TestParsedEvidenceDoesNotGuessPage(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := context.Background()
	a, e := l.ImportCourseware(ctx, "one", "slides.pptx", bytes.NewReader([]byte("fixture-original")), 1000)
	if e != nil {
		t.Fatal(e)
	}
	text := "这是一段完整的解析块原文，不能依靠前缀猜测页码。"
	blocks, _ := json.Marshal([]map[string]any{{"text": text, "page_idx": 2, "type": "text"}})
	md := publishCoursewareFixture(t, l, a, 3, map[string]string{"full.md": text, "content_list.json": string(blocks)})
	dir := path.Dir(md)
	full, e := l.ReadStudyCourseSource(ctx, "one", boardpkg.StudySourceRead{Source: boardpkg.StudyCourseSource{Path: a.Path}})
	if e != nil || full.Page != 3 || full.Representation != "parsed_markdown" {
		t.Fatal(full, e)
	}
	expectedFingerprint := boardpkg.StudyHash(boardpkg.StudyHash("fixture-original") + "/" + boardpkg.StudyHash(text) + "/" + boardpkg.StudyHash(string(blocks)))
	if full.Fingerprint != expectedFingerprint {
		t.Fatalf("fingerprint = %s, want %s", full.Fingerprint, expectedFingerprint)
	}
	partial, e := l.ReadStudyCourseSource(ctx, "one", boardpkg.StudySourceRead{Source: boardpkg.StudyCourseSource{Path: a.Path}, Limit: 16})
	if e != nil || partial.Page != 0 {
		t.Fatal("heuristic page", partial, e)
	}
	_ = os.WriteFile(l.Abs(dir+"/content_list.json"), []byte("[]"), 0600)
	if _, e = l.ResolveStudyCourseSource(ctx, "one", boardpkg.StudySourceRead{Source: full}); !errors.Is(e, boardpkg.ErrStudyConflict) {
		t.Fatal("page mapping changed", e)
	}
}

func TestLargeParsedCoursewareCanBeReadAndResolved(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	a, err := l.ImportCourseware(ctx, "one", "课件.pdf", strings.NewReader("fixture"), 1000)
	if err != nil {
		t.Fatal(err)
	}
	const size = 33 << 20
	if err := os.Truncate(l.Abs(a.Path), size); err != nil {
		t.Fatal(err)
	}
	const text = "虚拟地址通过页表转换为对应的物理地址。"
	md := publishCoursewareFixture(t, l, a, 1, map[string]string{"full.md": text})
	hits, err := l.SearchStudyCourseSources(ctx, "one", "虚拟地址")
	if err != nil || len(hits) != 1 || hits[0].Path != a.Path {
		t.Fatalf("search = %+v, %v", hits, err)
	}
	material, err := l.ReadCourseFile(ctx, "os", a.Path, 0)
	if err != nil {
		t.Fatal(err)
	}
	info := material.(map[string]any)
	inspected, ok := info["source"].(boardpkg.StudyCourseSource)
	if !ok || inspected.Text != text {
		t.Errorf("material read = %+v", info)
	}
	source, err := l.ReadStudyCourseSource(ctx, "one", boardpkg.StudySourceRead{Source: hits[0], Offset: hits[0].Offset})
	if err != nil || source.Text != text || source.Fingerprint == "" {
		t.Fatalf("canvas read = %+v, %v", source, err)
	}
	version, ok := info["version"].(string)
	if !ok || source.Fingerprint != boardpkg.StudyHash(version+"/"+boardpkg.StudyHash(text)+"/"+boardpkg.StudyHash("")) ||
		inspected.Fingerprint != source.Fingerprint {
		t.Fatalf("file and citation disagree: %v, %+v", version, source)
	}
	if reopened, err := l.ResolveStudyCourseSource(ctx, "one", boardpkg.StudySourceRead{Source: source}); err != nil || reopened.Text != text {
		t.Fatalf("resolve = %+v, %v", reopened, err)
	}
	f, err := os.OpenFile(l.Abs(a.Path), os.O_WRONLY, 0)
	if err != nil {
		t.Fatal(err)
	}
	_, err = f.WriteAt([]byte("!"), size-1)
	closeErr := f.Close()
	if err != nil || closeErr != nil {
		t.Fatal(err, closeErr)
	}
	if _, err := l.ResolveStudyCourseSource(ctx, "one", boardpkg.StudySourceRead{Source: source}); !errors.Is(err, boardpkg.ErrStudyConflict) {
		t.Fatalf("changed original accepted: %v", err)
	}
	if err := os.Remove(l.Abs(md)); err != nil {
		t.Fatal(err)
	}
	material, err = l.ReadCourseFile(ctx, "os", a.Path, 0)
	if err != nil {
		t.Fatal(err)
	}
	info = material.(map[string]any)
	if info["source"] != nil || info["version"] == nil || info["version"] == version {
		t.Fatalf("missing derivative should leave the original inspectable: %+v", info)
	}

	if err := os.Truncate(l.Abs(a.Path), 129<<20); err != nil {
		t.Fatal(err)
	}
	md = publishCoursewareFixture(t, l, a, 1, map[string]string{"full.md": text})
	material, err = l.ReadCourseFile(ctx, "os", a.Path, 0)
	if err != nil {
		t.Fatal(err)
	}
	info = material.(map[string]any)
	inspected, ok = info["source"].(boardpkg.StudyCourseSource)
	if info["version"] != nil || !ok || inspected.Text != text {
		t.Fatalf("large file should be readable without an edit version: %+v", info)
	}
	if reopened, err := l.ResolveStudyCourseSource(ctx, "one", boardpkg.StudySourceRead{Source: inspected}); err != nil || reopened.Text != text {
		t.Fatalf("resolve without edit version = %+v, %v", reopened, err)
	}
	if err := os.Truncate(l.Abs(md), size); err != nil {
		t.Fatal(err)
	}
	if _, err := l.ReadStudyCourseSource(ctx, "one", boardpkg.StudySourceRead{Source: hits[0]}); !errors.Is(err, boardpkg.ErrStudyLimit) {
		t.Fatalf("oversized Markdown accepted: %v", err)
	}

	root, err := os.OpenRoot(l.Root)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	cancelled, cancel := context.WithCancel(ctx)
	cancel()
	if hash, n, err := boardpkg.CourseFileVersion(cancelled, root, a.Path); hash != "" || n != 0 || !errors.Is(err, context.Canceled) {
		t.Fatalf("cancelled fingerprint = %q, %d, %v", hash, n, err)
	}
}

func TestParsedPageIndexRejectsAmbiguousOrMalformedMetadata(t *testing.T) {
	const text = "虚拟地址转换必须参照原文中的页表项。"
	const valid = `{"type":"text","text":"` + text + `","page_idx":2}`
	tests := []struct {
		name  string
		index string
		extra string
	}{
		{name: "multiple indexes", index: "[" + valid + "]", extra: "[" + valid + "]"},
		{name: "partially decoded index", index: "[" + valid + `,{"page_idx":"invalid"}]`},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			l, _ := reviewFixture(t)
			ctx := t.Context()
			a, err := l.ImportCourseware(ctx, "one", "slides.pdf", strings.NewReader("fixture"), 1000)
			if err != nil {
				t.Fatal(err)
			}
			files := map[string]string{"full.md": text, "content_list.json": tc.index}
			if tc.extra != "" {
				files["extra_content_list.json"] = tc.extra
			}
			publishCoursewareFixture(t, l, a, 3, files)
			hits, err := l.SearchCourseware(ctx, []string{"one"}, "虚拟地址", 10)
			if err != nil || len(hits) != 1 || hits[0].Page != 0 || hits[0].Snippet != text {
				t.Errorf("search should retain the passage without a page: %+v, %v", hits, err)
			}
			source, err := l.ReadStudyCourseSource(ctx, "one", boardpkg.StudySourceRead{Source: boardpkg.StudyCourseSource{Path: a.Path}})
			if err != nil || source.Text != text || source.Page != 0 {
				t.Errorf("evidence should retain the passage without a page: %+v, %v", source, err)
			}
		})
	}
}

func TestLargePlainTextAndVideoStayOutOfStudyContext(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	lecture, err := l.Store.Lecture(ctx, "one")
	if err != nil {
		t.Fatal(err)
	}
	plain := lecture.Dir + "/notes.txt"
	video := lecture.Dir + "/recording.mp4"
	for _, rel := range []string{plain, video} {
		if err := os.WriteFile(l.Abs(rel), nil, 0o600); err != nil {
			t.Fatal(err)
		}
		if err := os.Truncate(l.Abs(rel), 33<<20); err != nil {
			t.Fatal(err)
		}
	}
	read := func(p string) (boardpkg.StudyCourseSource, error) {
		return l.ReadStudyCourseSource(ctx, "one", boardpkg.StudySourceRead{Source: boardpkg.StudyCourseSource{Path: p}})
	}
	if _, err := read(plain); !errors.Is(err, boardpkg.ErrStudyLimit) {
		t.Fatalf("oversized plain text accepted: %v", err)
	}
	if source, err := read(video); err != nil || source.Availability != "unparsed" || source.Text != "" || source.Fingerprint != "" {
		t.Fatalf("video should contribute no file content: %+v, %v", source, err)
	}
}

func TestTranscriptEvidenceStartsAtActualHitAndBoundsVideoTime(t *testing.T) {
	l, segs := reviewFixture(t)
	ctx := context.Background()
	lec, _ := l.Store.Lecture(ctx, "one")
	_ = os.WriteFile(l.Abs(lec.Dir+"/recording.mp4"), []byte("local video fixture"), 0600)
	hits, e := l.SearchStudyCourseSources(ctx, "one", "TLB")
	if e != nil {
		t.Fatal(e)
	}
	var source boardpkg.StudyCourseSource
	for _, h := range hits {
		if h.TimeStartMs == segs[1].StartMs {
			source = h
			break
		}
	}
	if source.Path == "" || source.Offset == 0 {
		t.Fatal("missing actual hit offset", hits)
	}
	out, e := l.ReadStudyCourseSource(ctx, "one", boardpkg.StudySourceRead{Source: source, Offset: source.Offset})
	if e != nil || out.TimeStartMs != segs[1].StartMs || out.VideoPath == "" {
		t.Fatal(out, e)
	}
	if _, e = l.ResolveStudyCourseSource(ctx, "one", boardpkg.StudySourceRead{Source: out}); e != nil {
		t.Fatal(e)
	}
	short, e := l.ReadStudyCourseSource(ctx, "one", boardpkg.StudySourceRead{Source: source, Offset: source.Offset, Limit: 1})
	if e != nil || short.TimeStartMs != 0 || short.VideoPath != "" {
		t.Fatal("timestamp advertised without words", short, e)
	}
}

func TestTranscriptReadTimeCoversLaterQuotedSentences(t *testing.T) {
	l, segs := reviewFixture(t)
	ctx := context.Background()
	lec, _ := l.Store.Lecture(ctx, "one")
	_ = os.WriteFile(l.Abs(lec.Dir+"/recording.mp4"), []byte("local video"), 0600)
	out, e := l.ReadStudyCourseSource(ctx, "one", boardpkg.StudySourceRead{Source: boardpkg.StudyCourseSource{Path: lec.Dir + "/transcript.md", TimeStartMs: segs[0].StartMs}})
	if e != nil || out.TimeStartMs != segs[0].StartMs || out.TimeEndMs != segs[1].EndMs || out.VideoPath == "" {
		t.Fatal(out, e)
	}
	resolved, e := l.ResolveStudyCourseSource(ctx, "one", boardpkg.StudySourceRead{Source: out})
	if e != nil || resolved.TimeEndMs != out.TimeEndMs {
		t.Fatal(resolved, e)
	}
}

func TestSearchCoordinatesFollowMatchedBlock(t *testing.T) {
	const before = "The title from the preceding page"
	const hit = "The requested virtual addressing formula"
	const after = "The rest of the next page"
	for _, tc := range []struct {
		name      string
		duplicate bool
		want      int
	}{
		{"adjacent", false, 2}, {"repeated", true, 0},
	} {
		t.Run(tc.name, func(t *testing.T) {
			ctx := t.Context()
			l, _ := reviewFixture(t)
			a, err := l.ImportCourseware(ctx, "one", "slides.pdf", strings.NewReader("fixture"), 1000)
			if err != nil {
				t.Fatal(err)
			}
			pages := boardpkg.PageIndex{{Type: "text", Text: before, Page: 0}, {Type: "text", Text: hit, Page: 1}, {Type: "text", Text: after, Page: 2}}
			if tc.duplicate {
				row := pages[1]
				row.Page = 2
				pages = append(pages, row)
			}
			raw, err := json.Marshal(pages)
			if err != nil {
				t.Fatal(err)
			}
			publishCoursewareFixture(t, l, a, 3, map[string]string{"full.md": strings.Join([]string{before, hit, after}, "\n\n"), "content_list.json": string(raw)})
			rows, err := l.UnifiedSearch(ctx, "virtual addressing", lectureBoard(t, l, "one"), "", 10)
			if err != nil || len(rows) != 1 || rows[0].Kind != "courseware" {
				t.Fatal(rows, err)
			}
			if rows[0].Page != tc.want {
				t.Errorf("matched block page = %d, want %d", rows[0].Page, tc.want)
			}
			encoded, err := json.Marshal(rows[0])
			if err != nil || bytes.Contains(encoded, []byte(`"start_ms"`)) {
				t.Errorf("non-media time in hit: %s, %v", encoded, err)
			}
		})
	}
}

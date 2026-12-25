package library

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/courses"
	"github.com/walkerkiller/coursive/daemon/internal/store"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

func TestCourseFileMetadataSurvivesRenameReindexAndUndo(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	original := "source"
	version := vault.MaterialHash([]byte(original))
	asset, err := l.ImportCourseware(ctx, "one", "原课件.pdf", strings.NewReader(original), 1024)
	if err != nil {
		t.Fatal(err)
	}
	changed, err := l.GenerateCourseware(ctx, asset, 1024, func(_, out string) (int, string, error) {
		return writeCoursewareFixture(out, originalParseText)
	})
	if err != nil || !changed {
		t.Fatalf("parse fixture publication = %t, %v", changed, err)
	}
	asset, err = l.CoursewareAt(ctx, "one", asset.Path)
	if err != nil {
		t.Fatal(err)
	}
	originalMD := canvas.CoursewareInfo(asset).Parse.MD
	const provenance = `{"version":9007199254740993,"tool":"external"}`
	const regions = `[{"page":2,"x":0.25}]`
	var fields, parse map[string]json.RawMessage
	if err := json.Unmarshal(asset.Meta, &fields); err != nil {
		t.Fatal(err)
	}
	if err := json.Unmarshal(fields["parse"], &parse); err != nil {
		t.Fatal(err)
	}
	fields["provenance"] = json.RawMessage(provenance)
	parse["regions"] = json.RawMessage(regions)
	fields["parse"], err = json.Marshal(parse)
	if err != nil {
		t.Fatal(err)
	}
	asset.Meta, err = json.MarshalIndent(fields, "", "  ")
	if err != nil {
		t.Fatal(err)
	}
	if err := l.Store.PutAsset(ctx, asset); err != nil {
		t.Fatal(err)
	}
	if err := l.WriteLectureJSON(ctx, "one"); err != nil {
		t.Fatal(err)
	}
	check := func(active, former, md string) store.Asset {
		t.Helper()
		current, ok := l.FormerCourseware(ctx, former)
		if !ok || current.Path != active {
			t.Fatalf("former address %q = %q, %t", former, current.Path, ok)
		}
		meta := canvas.CoursewareInfo(current)
		if meta.Parse == nil || meta.Parse.MD != md || meta.ParseInput != version {
			t.Fatalf("parse reference = %+v", meta)
		}
		var got, gotParse map[string]json.RawMessage
		if err := json.Unmarshal(current.Meta, &got); err != nil {
			t.Fatal(err)
		}
		if err := json.Unmarshal(got["parse"], &gotParse); err != nil {
			t.Fatal(err)
		}
		gotProvenance, _ := json.Marshal(got["provenance"])
		gotRegions, _ := json.Marshal(gotParse["regions"])
		if string(gotProvenance) != provenance || string(gotRegions) != regions {
			t.Fatalf("opaque metadata was lost or changed: %s", current.Meta)
		}
		return current
	}
	batch, err := l.PreviewCourseFiles(ctx, "os", []courses.CourseFileEdit{{Op: "rename", Path: asset.Path, Name: "新课件.pdf", Version: version}})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := l.CommitCourseFileBatch(ctx, batch.ID, false); err != nil {
		t.Fatal(err)
	}
	moved := strings.TrimSuffix(asset.Path, "原课件.pdf") + "新课件.pdf"
	movedMD := canvas.ParsedDir(moved) + strings.TrimPrefix(originalMD, canvas.ParsedDir(asset.Path))
	current := check(moved, asset.Path, movedMD)
	if _, err := l.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	reindexed := check(moved, asset.Path, movedMD)
	for old, new := range map[string]string{"external": "other", "0.25": "0.5"} {
		edited := reindexed
		edited.Meta = json.RawMessage(strings.Replace(string(reindexed.Meta), old, new, 1))
		if err := l.Store.PutAsset(ctx, edited); err != nil {
			t.Fatal(err)
		}
		if _, err := l.CommitCourseFileBatch(ctx, batch.ID, true); !errors.Is(err, canvas.ErrStudyConflict) {
			t.Fatalf("undo accepted metadata change %s → %s: %v", old, new, err)
		}
	}
	if err := l.Store.PutAsset(ctx, reindexed); err != nil {
		t.Fatal(err)
	}
	if string(current.Meta) == string(reindexed.Meta) {
		t.Fatal("reindex fixture did not exercise the manifest's indentation")
	}
	if _, err := l.CommitCourseFileBatch(ctx, batch.ID, true); err != nil {
		t.Fatal(err)
	}
	check(asset.Path, moved, originalMD)
	if _, err := l.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	check(asset.Path, moved, originalMD)
}

func TestCourseFilesOrganizeUndoAndReindex(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := context.Background()
	if err := l.Store.UpsertLectures(ctx, []store.Lecture{{ID: "second", CourseID: "os", Title: "第二节"}}); err != nil {
		t.Fatal(err)
	}
	course, _, dir, err := l.EnsureLecture(ctx, "second")
	if err != nil {
		t.Fatal(err)
	}
	if err := l.WriteLectureJSON(ctx, "second"); err != nil {
		t.Fatal(err)
	}
	asset, err := l.ImportCourseware(ctx, "one", "旧 讲义.pdf", strings.NewReader("original courseware"), 1024)
	if err != nil {
		t.Fatal(err)
	}
	parsed := publishCoursewareFixture(t, l, asset, 1, map[string]string{"full.md": "# 讲义\n这里讲的是虚拟地址。"})
	note, err := l.SaveNote(ctx, store.Note{CourseID: "os", Title: "我的笔记", Body: "\n\n可替换的笔记正文。", Source: "user"})
	if err != nil {
		t.Fatal(err)
	}
	oldNote, err := os.ReadFile(l.Abs(note.Path))
	if err != nil {
		t.Fatal(err)
	}
	inbox := course.Dir + "/" + courses.CourseInbox
	if err := os.Mkdir(l.Abs(inbox), 0o700); err != nil {
		t.Fatal(err)
	}
	intake := inbox + "/补充.pdf"
	if err := os.WriteFile(l.Abs(intake), []byte("supplement"), 0o600); err != nil {
		t.Fatal(err)
	}
	read, err := l.ReadCourseFile(ctx, "os", asset.Path, 0)
	if err != nil || read.(map[string]any)["version"] != vault.MaterialHash([]byte("original courseware")) {
		t.Fatalf("read = %v, %v", read, err)
	}
	source, err := l.ReadStudyCourseSource(ctx, "one", canvas.StudySourceRead{Source: canvas.StudyCourseSource{Path: asset.Path}})
	if err != nil || !strings.Contains(source.Text, "虚拟地址") {
		t.Fatalf("source = %+v, %v", source, err)
	}
	batch, err := l.PreviewCourseFiles(ctx, "os", []courses.CourseFileEdit{
		{Op: "move", Path: asset.Path, Version: vault.MaterialHash([]byte("original courseware")), LectureID: "second", Name: "新讲义.pdf"},
		{Op: "edit_markdown", Path: note.Path, Version: vault.MaterialHash(oldNote), Old: "可替换", New: "已经修改"},
		{Op: "import", Path: intake, Version: vault.MaterialHash([]byte("supplement")), LectureID: "one"},
	})
	if err != nil || batch.State != "pending" || len(batch.Lines) != 3 {
		t.Fatalf("preview = %+v, %v", batch, err)
	}
	if _, err := os.Stat(l.Abs(asset.Path)); err != nil {
		t.Fatal("preview changed the source", err)
	}
	if _, err := os.Stat(l.Abs(courses.CourseBatchDir)); !os.IsNotExist(err) {
		t.Fatalf("preview persisted a receipt: %v", err)
	}
	moved := dir + "/courseware/新讲义.pdf"
	if got, err := l.CommitCourseFileBatch(ctx, batch.ID, false); err != nil || got.State != "applied" {
		t.Fatalf("apply = %+v, %v", got, err)
	}
	if _, err := os.Stat(l.Abs(asset.Path)); !os.IsNotExist(err) {
		t.Fatal("old file was not moved", err)
	}
	if result, err := l.Store.Note(ctx, note.ID); err != nil || result.Body != "已经修改的笔记正文。" || result.Source != "user" {
		t.Fatalf("updated note = %+v, %v", result, err)
	}
	if _, err := l.CommitCourseFileBatch(ctx, batch.ID, false); err != nil {
		t.Fatal("apply must be idempotent", err)
	}
	checkAlias := func(lib *Library) {
		t.Helper()
		result, err := lib.ResolveStudyCourseSource(ctx, "one", canvas.StudySourceRead{Source: source})
		if err != nil || result.Path != moved || result.Text != source.Text {
			t.Fatalf("source link = %+v, %v", result, err)
		}
		f, err := lib.OpenFormerCourseware(ctx, parsed)
		if err != nil {
			t.Fatal(err)
		}
		b, err := io.ReadAll(f)
		f.Close()
		if err != nil || !strings.Contains(string(b), "虚拟地址") {
			t.Fatalf("parsed old path = %s, %v", b, err)
		}
	}
	checkAlias(l)
	reindexed, err := store.Open(filepath.Join(t.TempDir(), "index.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer reindexed.Close()
	second, err := Open(l.Root, reindexed)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := second.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	checkAlias(second)
	if got, err := l.CommitCourseFileBatch(ctx, batch.ID, true); err != nil || got.State != "undone" {
		t.Fatalf("undo = %+v, %v", got, err)
	}
	restored, err := os.ReadFile(l.Abs(note.Path))
	if err != nil || string(restored) != string(oldNote) {
		t.Fatal("undo did not restore the note bytes", err)
	}
	if b, err := os.ReadFile(l.Abs(intake)); err != nil || string(b) != "supplement" {
		t.Fatal("undo did not return the import to the inbox", err)
	}
	if active, ok := l.FormerCourseware(ctx, moved); !ok || active.Path != asset.Path {
		t.Fatal("references created after the move stopped resolving", active)
	}
	if _, err := second.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	if assets, err := second.Courseware(ctx, "one"); err != nil || len(assets) != 1 || assets[0].Path != asset.Path {
		t.Fatal("peer kept a stale asset after undo", assets, err)
	}
	archive, err := l.PreviewCourseFiles(ctx, "os", []courses.CourseFileEdit{{Op: "archive", Path: asset.Path, Version: vault.MaterialHash([]byte("original courseware"))}})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := l.CommitCourseFileBatch(ctx, archive.ID, false); err != nil {
		t.Fatal(err)
	}
	if active, ok := l.FormerCourseware(ctx, asset.Path); !ok || !strings.Contains(active.Path, "/归档/") {
		t.Fatal("archive did not preserve the old reference", active)
	}
}

func TestCourseFileBatchRefusesStaleAndOutOfScopeChanges(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := context.Background()
	asset, err := l.ImportCourseware(ctx, "one", "课件.pdf", strings.NewReader("initial"), 1024)
	if err != nil {
		t.Fatal(err)
	}
	change := courses.CourseFileEdit{Op: "rename", Path: asset.Path, Name: "改名.pdf", Version: vault.MaterialHash([]byte("initial"))}
	err = l.Store.UpsertCourse(ctx, store.Course{ID: "other", Title: "另一门课"})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := l.PreviewCourseFiles(ctx, "other", []courses.CourseFileEdit{change}); !errors.Is(err, canvas.ErrStudyInvalid) {
		t.Fatal("course escape", err)
	}
	lec, _ := l.Store.Lecture(ctx, "one")
	bad := courses.CourseFileEdit{Op: "edit_markdown", Path: lec.Dir + "/transcript.md", Version: "wrong", Old: "abc", New: "def"}
	if _, err := l.PreviewCourseFiles(ctx, "os", []courses.CourseFileEdit{change, bad}); !errors.Is(err, canvas.ErrStudyConflict) {
		t.Fatal("invalid batch was prepared", err)
	}
	batch, err := l.PreviewCourseFiles(ctx, "os", []courses.CourseFileEdit{change})
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(l.Abs(asset.Path), []byte("externally updated"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := l.CommitCourseFileBatch(ctx, batch.ID, false); !errors.Is(err, canvas.ErrStudyConflict) {
		t.Fatal("stale preview applied", err)
	}
	change.Version = vault.MaterialHash([]byte("externally updated"))
	batch, err = l.PreviewCourseFiles(ctx, "os", []courses.CourseFileEdit{change})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := l.CommitCourseFileBatch(ctx, batch.ID, false); err != nil {
		t.Fatal(err)
	}
	active, _ := l.FormerCourseware(ctx, asset.Path)
	if err := os.WriteFile(l.Abs(active.Path), []byte("new edit after move"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := l.CommitCourseFileBatch(ctx, batch.ID, true); !errors.Is(err, canvas.ErrStudyConflict) {
		t.Fatal("undo overwrote the newer edit", err)
	}
	if b, err := os.ReadFile(l.Abs(active.Path)); err != nil || string(b) != "new edit after move" {
		t.Fatal("new content was lost", err)
	}
}

func TestCourseReceiptRetention(t *testing.T) {
	root, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	if err := courses.EnsureReceiptDir(root); err != nil {
		t.Fatal(err)
	}
	old, fresh := courses.CourseReceiptPath(canvas.NewID()), courses.CourseReceiptPath(canvas.NewID())
	for _, name := range []string{old, fresh, courses.CourseBatchDir + "/keep.txt"} {
		if err := root.WriteFile(name, []byte("receipt"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	now := time.Now()
	past := now.Add(-31 * 24 * time.Hour)
	if err := root.Chtimes(old, past, past); err != nil {
		t.Fatal(err)
	}
	if err := courses.PruneCourseReceipts(root, now); err != nil {
		t.Fatal(err)
	}
	if _, err := root.Stat(old); !os.IsNotExist(err) {
		t.Fatal(err)
	}
	for _, name := range []string{fresh, courses.CourseBatchDir + "/keep.txt"} {
		if _, err := root.Stat(name); err != nil {
			t.Fatal(err)
		}
	}
}

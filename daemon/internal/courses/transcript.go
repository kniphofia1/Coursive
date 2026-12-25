package courses

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path"
	"regexp"
	"strconv"
	"strings"
	"unicode/utf8"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

const TranscriptSRT = "transcript.srt"

const TranscriptMarkdown = "transcript.md"

type transcriptMetadata struct {
	Engine    string `json:"engine"`
	Segments  *int   `json:"segments"`
	DurationS int64  `json:"duration_seconds"`
}

// SaveTranscript writes transcript.srt and transcript.md and indexes segments.
func (l *Service) SaveTranscript(ctx context.Context, lectureID string, segs []store.Segment, engine string) error {
	return l.saveTranscript(ctx, lectureID, segs, engine, false)
}

func (l *Service) SaveNewTranscript(ctx context.Context, lectureID string, segs []store.Segment, engine string) error {
	return l.saveTranscript(ctx, lectureID, segs, engine, true)
}

func (l *Service) saveTranscript(ctx context.Context, lectureID string, segs []store.Segment, engine string, onlyNew bool) error {
	l.Commits.Lock()
	defer l.Commits.Unlock()
	c, lec, dir, err := l.ensureLectureLocked(ctx, lectureID)
	if err != nil {
		return err
	}
	if onlyNew {
		root, e := os.OpenRoot(l.Root)
		if e != nil {
			return e
		}
		defer root.Close()
		for _, name := range []string{TranscriptSRT, TranscriptMarkdown} {
			if _, e := root.Lstat(dir + "/" + name); !errors.Is(e, os.ErrNotExist) {
				return errors.New("已有转写或无法确认文件状态，请手动检查")
			}
		}
		if lec.Segments > 0 {
			return errors.New("已有转写")
		}
	}
	srt, md := RenderTranscript(c, lec, segs, engine)
	var duration int64
	if len(segs) > 0 {
		duration = segs[len(segs)-1].EndMs / 1000
	}
	count := len(segs)
	meta, err := json.Marshal(transcriptMetadata{Engine: engine, Segments: &count, DurationS: duration})
	if err != nil {
		return err
	}
	asset := store.Asset{
		LectureID: lectureID, Kind: "transcript", Path: dir + "/" + TranscriptSRT,
		Bytes: int64(len(srt)), Meta: meta,
	}
	_, err = l.applyTranscript(ctx, lec, segs, &asset, []transcriptFile{
		{path: asset.Path, data: srt},
		{path: dir + "/" + TranscriptMarkdown, data: md},
	})
	return err
}

func RenderTranscript(c store.Course, lec store.Lecture, segs []store.Segment, engine string) ([]byte, []byte) {
	var srt, md strings.Builder
	for i, g := range segs {
		fmt.Fprintf(&srt, "%d\n%s --> %s\n%s\n\n", i+1, FmtSRT(g.StartMs), FmtSRT(g.EndMs), strings.TrimSpace(g.Text))
	}
	fmt.Fprintf(&md, "---\nschema: coursive/transcript@1\ncourse: %q\nlecture: %q\nlecture_id: %q\ndate: %q\nengine: %s\nsegments: %d\n---\n\n",
		c.Title, lec.Title, lec.ID, lec.Date, engine, len(segs))
	fmt.Fprintf(&md, "# %s · %s 转写稿\n\n", c.Title, lec.Title)
	md.WriteString("> 每段以 `[mm:ss]` 开头，表示该段在录像中的起始时间。\n\n")
	// Group utterances into ~60s paragraphs for readability.
	var para []string
	var paraStart int64 = -1
	flush := func() {
		if len(para) > 0 {
			fmt.Fprintf(&md, "[%s] %s\n\n", canvas.FmtClock(paraStart), strings.Join(para, ""))
		}
		para, paraStart = nil, -1
	}
	for _, g := range segs {
		if paraStart < 0 {
			paraStart = g.StartMs
		}
		para = append(para, strings.TrimSpace(g.Text)+punct(g.Text))
		if g.EndMs-paraStart >= 60000 {
			flush()
		}
	}
	flush()
	return []byte(srt.String()), []byte(md.String())
}

func (l *Service) removeTranscript(ctx context.Context, lectureID string) (int64, error) {
	l.Commits.Lock()
	defer l.Commits.Unlock()
	lec, err := l.Store.Lecture(ctx, lectureID)
	if err != nil {
		return 0, err
	}
	return l.applyTranscript(ctx, lec, nil, nil, nil)
}

type transcriptFile struct {
	path string
	data []byte // nil deletes a file
}

// applyTranscript publishes the files and the index under commits.
func (l *Service) applyTranscript(ctx context.Context, lecture store.Lecture, segs []store.Segment, asset *store.Asset, files []transcriptFile) (int64, error) {
	if err := l.RecoverMirrors(ctx); err != nil {
		return 0, err
	}
	if lecture.Dir == "" && asset == nil {
		return 0, l.Store.ReplaceTranscript(ctx, "", lecture.ID, nil, nil, nil)
	}
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return 0, err
	}
	defer root.Close()
	course, err := l.Store.Course(ctx, lecture.CourseID)
	if err != nil {
		return 0, err
	}
	if !canvas.HasCleanCoursePath(course, lecture.Dir) {
		return 0, canvas.ErrStudyInvalid
	}
	if err := canvas.CheckedStudyDir(root, lecture.Dir, false); err != nil {
		if asset == nil && errors.Is(err, os.ErrNotExist) {
			return 0, l.Store.ReplaceTranscript(ctx, "", lecture.ID, nil, nil, nil)
		}
		return 0, err
	}
	indexed, err := l.Store.Assets(ctx, lecture.ID)
	if err != nil {
		return 0, err
	}
	if asset == nil {
		files = []transcriptFile{{path: lecture.Dir + "/" + TranscriptSRT}, {path: lecture.Dir + "/" + TranscriptMarkdown}}
	}
	var changes []store.CourseAssetChange
	if asset == nil {
		// Remove declarations for standard files actually being removed, even
		// when their directory was copied before the SQLite index was rebuilt.
		for _, file := range files {
			if _, err := root.Lstat(file.path); err == nil {
				changes = append(changes, store.CourseAssetChange{Before: &store.Asset{
					LectureID: lecture.ID, Kind: "transcript", Path: file.path,
				}})
			}
		}
	}
	for _, previous := range indexed {
		if previous.Kind != "transcript" {
			continue
		}
		changes = append(changes, store.CourseAssetChange{Before: &previous})
		if asset == nil {
			if !lectureContainsAsset(lecture.Dir, previous.Path) {
				return 0, canvas.ErrStudyInvalid
			}
			if previous.Path != files[0].path && previous.Path != files[1].path {
				files = append(files, transcriptFile{path: previous.Path})
			}
		}
	}
	if asset != nil {
		changes = append(changes, store.CourseAssetChange{After: asset})
	}
	manifest, err := l.LectureAssetManifest(ctx, root, course, lecture, changes, true)
	if err != nil {
		return 0, err
	}
	var freed int64
	m := l.BeginMirror()
	err = l.Store.ReplaceTranscript(ctx, m.Token(), lecture.ID, segs, asset, func() error {
		for _, f := range files {
			if err := canvas.CheckedStudyDir(root, path.Dir(f.path), false); err != nil &&
				!(f.data == nil && errors.Is(err, os.ErrNotExist)) {
				return err
			}
			before, err := MirrorFileBytes(root, f.path)
			if err != nil {
				return err
			}
			if err := m.ReplaceRooted(root, f.path, before, f.data); err != nil {
				return err
			}
			if f.data == nil {
				freed += int64(len(before))
			}
		}
		return m.ReplaceRooted(root, manifest.Path, manifest.Before, manifest.After)
	})
	m.Finish(ctx, err)
	if err != nil {
		return 0, err
	}
	return freed, nil
}

func (l *Service) reindexTranscript(ctx context.Context, root *os.Root, lecture, dir string, files []LectureManifestFile) (bool, error) {
	rel := dir + "/" + TranscriptSRT
	raw, err := MirrorFileBytes(root, rel)
	if err != nil || raw == nil {
		return false, nil
	}
	segs := ParseSRT(string(raw))
	if len(segs) == 0 && len(bytes.TrimSpace(raw)) > 0 {
		return false, nil
	}
	var asset *store.Asset
	for _, file := range files {
		if file.Kind != "transcript" || file.Path != TranscriptSRT {
			continue
		}
		if asset != nil || (file.Bytes > 0 && file.Bytes != int64(len(raw))) {
			return false, nil
		}
		var info transcriptMetadata
		if json.Unmarshal(file.Meta, &info) == nil && info.Segments != nil && *info.Segments != len(segs) {
			return false, nil
		}
		asset = &store.Asset{LectureID: lecture, Kind: "transcript", Path: rel, Bytes: int64(len(raw)), Meta: file.Meta}
	}
	if asset != nil {
		return true, l.Store.IndexTranscript(ctx, *asset, segs)
	}
	// An older library can have an SRT without a file entry.
	return true, l.Store.ReplaceSegments(ctx, lecture, segs)
}

func punct(s string) string {
	s = strings.TrimSpace(s)
	if s == "" {
		return ""
	}
	r, _ := utf8.DecodeLastRuneInString(s)
	if strings.ContainsRune("。！？，、；：.!?,", r) {
		return ""
	}
	return "，"
}

func FmtSRT(ms int64) string {
	return fmt.Sprintf("%02d:%02d:%02d,%03d", ms/3600000, ms%3600000/60000, ms%60000/1000, ms%1000)
}

var srtTime = regexp.MustCompile(`(\d+):(\d+):(\d+)[,.](\d+)\s*-->\s*(\d+):(\d+):(\d+)[,.](\d+)`)

// srtMs reads one SRT clock. Fields are decimal even with a leading zero
// ("08" is eight); the fraction is in milliseconds whatever its width.
func srtMs(h, mi, se, frac string) int64 {
	n := func(s string) int64 {
		v, _ := strconv.ParseInt(s, 10, 64)
		return v
	}
	frac = (frac + "000")[:3]
	return n(h)*3600000 + n(mi)*60000 + n(se)*1000 + n(frac)
}

func ParseSRT(s string) []store.Segment {
	var out []store.Segment
	blocks := regexp.MustCompile(`\r?\n\r?\n`).Split(strings.TrimSpace(s), -1)
	for _, b := range blocks {
		lines := strings.Split(strings.TrimSpace(b), "\n")
		for i, ln := range lines {
			m := srtTime.FindStringSubmatch(ln)
			if m == nil {
				continue
			}
			text := strings.TrimSpace(strings.Join(lines[i+1:], " "))
			out = append(out, store.Segment{Idx: len(out), StartMs: srtMs(m[1], m[2], m[3], m[4]), EndMs: srtMs(m[5], m[6], m[7], m[8]), Text: text})
			break
		}
	}
	return out
}

package courses

import (
	"context"
	"errors"
	"fmt"
	"os"
	"regexp"
	"slices"
	"sort"
	"strconv"
	"strings"
	"unicode/utf8"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

const TimelineFilename = "timeline.txt"

var timelineLine = regexp.MustCompile(`^(\d{1,3}:\d{2}(?::\d{2})?)\s*[-–—~～]\s*(\d{1,3}:\d{2}(?::\d{2})?)\s*[:：]?\s*(.+)$`)

func parseClock(s string) (int64, bool) {
	parts := strings.Split(s, ":")
	var sec int64
	for _, p := range parts {
		n, err := strconv.ParseInt(p, 10, 64)
		if err != nil {
			return 0, false
		}
		sec = sec*60 + n
	}
	return sec * 1000, len(parts) == 2 || len(parts) == 3
}

// skillClock formats like the skill's timeline tools: MM:SS, minutes past 59
// kept as is (e.g. 95:30).
func skillClock(ms int64) string {
	s := ms / 1000
	return fmt.Sprintf("%02d:%02d", s/60, s%60)
}

// ParseTimeline reads timeline text, tolerating list markers and numbering.
func ParseTimeline(text string) []store.Chapter {
	var out []store.Chapter
	strip := regexp.MustCompile(`^\s*(?:[-*•]\s*|\d+\s*[.)）]\s*|[（(]\d+[）)]\s*)`)
	for _, raw := range strings.Split(text, "\n") {
		line := strings.TrimSpace(strip.ReplaceAllString(strings.TrimSpace(raw), ""))
		m := timelineLine.FindStringSubmatch(line)
		if m == nil {
			continue
		}
		a, ok1 := parseClock(m[1])
		b, ok2 := parseClock(m[2])
		if ok1 && ok2 {
			out = append(out, store.Chapter{StartMs: a, EndMs: b, Title: strings.Join(strings.Fields(m[3]), " ")})
		}
	}
	return out
}

// NormalizeTimeline orders chapters, starts the first at 0, closes gaps and
// overlaps so chapters tile the lecture, and ends the last at durMs when known.
func NormalizeTimeline(chs []store.Chapter, durMs int64) ([]store.Chapter, error) {
	var in []store.Chapter
	for _, c := range chs {
		c.Title = strings.TrimSpace(c.Title)
		if c.Title == "" {
			continue
		}
		if utf8.RuneCountInString(c.Title) > 60 {
			c.Title = string([]rune(c.Title)[:60])
		}
		if c.StartMs < 0 {
			c.StartMs = 0
		}
		if durMs > 0 && c.StartMs >= durMs {
			continue
		}
		in = append(in, c)
	}
	if len(in) == 0 {
		return nil, errors.New("大纲为空")
	}
	sort.SliceStable(in, func(i, j int) bool { return in[i].StartMs < in[j].StartMs })
	in[0].StartMs = 0
	var out []store.Chapter
	for i, c := range in {
		end := c.EndMs
		if i+1 < len(in) {
			end = in[i+1].StartMs
		} else if durMs > 0 {
			end = durMs
		}
		if end-c.StartMs < 10000 && len(out) > 0 && i+1 < len(in) {
			continue // too short to be a chapter; the previous one absorbs it
		}
		if end <= c.StartMs {
			end = c.StartMs + 60000
		}
		if len(out) > 0 {
			out[len(out)-1].EndMs = c.StartMs
		}
		c.EndMs = end
		c.Idx = len(out)
		out = append(out, c)
	}
	return out, nil
}

func FormatTimeline(chs []store.Chapter) string {
	var b strings.Builder
	for _, c := range chs {
		fmt.Fprintf(&b, "%s-%s：%s\n", skillClock(c.StartMs), skillClock(c.EndMs), c.Title)
	}
	return b.String()
}

// SaveTimeline normalizes and stores a lecture's outline as timeline.txt
// and in the index.
func (l *Service) SaveTimeline(ctx context.Context, lectureID string, chs []store.Chapter) ([]store.Chapter, error) {
	return l.saveTimeline(ctx, lectureID, chs, nil)
}

func (l *Service) SaveTimelineIfCurrent(ctx context.Context, lectureID string, chs, expected []store.Chapter) ([]store.Chapter, error) {
	if expected == nil {
		return nil, canvas.ErrStudyInvalid
	}
	return l.saveTimeline(ctx, lectureID, chs, expected)
}

func (l *Service) saveTimeline(ctx context.Context, lectureID string, chs, expected []store.Chapter) ([]store.Chapter, error) {
	l.Commits.Lock()
	defer l.Commits.Unlock()
	if err := l.RecoverMirrors(ctx); err != nil {
		return nil, err
	}
	_, lec, _, err := l.ensureLectureLocked(ctx, lectureID)
	if err != nil {
		return nil, err
	}
	chs, err = l.LectureTimeline(ctx, lec, chs)
	if err != nil {
		return nil, err
	}
	if err := l.writeTimeline(ctx, lec, chs, expected); err != nil {
		return nil, err
	}
	return chs, nil
}

// LectureTimeline returns the chapters as SaveTimeline will index them.
func (l *Service) LectureTimeline(ctx context.Context, lec store.Lecture, chs []store.Chapter) ([]store.Chapter, error) {
	dur := lec.DurationS * 1000
	if dur == 0 {
		if segs, _ := l.Store.Segments(ctx, lec.ID, 0, 0); len(segs) > 0 {
			dur = segs[len(segs)-1].EndMs
		}
	}
	return NormalizeTimeline(chs, dur)
}

func (l *Service) DeleteTimeline(ctx context.Context, lectureID string) error {
	return l.restoreTimeline(ctx, lectureID, nil, nil)
}

// RestoreTimelineIfCurrent restores the exact indexed times, even if the
// lecture duration changed. An empty previous outline removes timeline.txt.
func (l *Service) RestoreTimelineIfCurrent(ctx context.Context, lectureID string, previous, written []store.Chapter) error {
	if len(written) == 0 {
		return canvas.ErrStudyInvalid
	}
	if len(previous) == 0 {
		previous = nil
	}
	return l.restoreTimeline(ctx, lectureID, previous, written)
}

func (l *Service) restoreTimeline(ctx context.Context, lectureID string, previous, expected []store.Chapter) error {
	l.Commits.Lock()
	defer l.Commits.Unlock()
	if err := l.RecoverMirrors(ctx); err != nil {
		return err
	}
	lec, err := l.Store.Lecture(ctx, lectureID)
	if err != nil {
		return err
	}
	return l.writeTimeline(ctx, lec, previous, expected)
}

// writeTimeline publishes the file and its manifest while SQLite is open.
// The caller has recovered outstanding journals under commits.
func (l *Service) writeTimeline(ctx context.Context, lec store.Lecture, chapters, expected []store.Chapter) error {
	if lec.Dir == "" {
		return l.Store.ReplaceTimelineMirrored(ctx, "", lec.ID, chapters, expected, nil)
	}
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return err
	}
	defer root.Close()
	if err := canvas.CheckedStudyDir(root, lec.Dir, false); err != nil {
		if expected != nil && errors.Is(err, os.ErrNotExist) {
			return store.ErrTimelineChanged
		}
		if chapters == nil && errors.Is(err, os.ErrNotExist) {
			return l.Store.ReplaceTimeline(ctx, lec.ID, nil)
		}
		return err
	}

	rel := lec.Dir + "/" + TimelineFilename
	before, err := MirrorFileBytes(root, rel)
	if err != nil {
		return err
	}
	if expected != nil && !timelineMatchesFile(before, expected) {
		return store.ErrTimelineChanged
	}
	var after []byte
	var timeline string
	if chapters != nil {
		after = []byte(FormatTimeline(chapters))
		timeline = TimelineFilename
	}
	manifest, err := l.lectureTimelineManifest(ctx, root, lec, timeline)
	if err != nil {
		return err
	}
	m := l.BeginMirror()
	err = l.Store.ReplaceTimelineMirrored(ctx, m.Token(), lec.ID, chapters, expected, func() error {
		if before != nil || after != nil {
			if err := m.ReplaceRooted(root, rel, before, after); err != nil {
				return err
			}
		}
		return m.ReplaceRooted(root, manifest.Path, manifest.Before, manifest.After)
	})
	m.Finish(ctx, err)
	return err
}

func timelineMatchesFile(raw []byte, expected []store.Chapter) bool {
	text := string(raw)
	canonical := FormatTimeline(expected)
	if text == canonical {
		return true
	}
	parsed := ParseTimeline(text)
	lines := 0
	for line := range strings.SplitSeq(text, "\n") {
		if strings.TrimSpace(line) != "" {
			lines++
		}
	}
	// The portable format stores whole seconds. Ignore line endings and
	// accepted list formatting while keeping unrecognized file content safe.
	return lines == len(parsed) && slices.Equal(parsed, ParseTimeline(canonical))
}

func (l *Service) reindexTimeline(ctx context.Context, root *os.Root, dir string, manifest LectureManifest) (bool, error) {
	raw, err := MirrorFileBytes(root, dir+"/"+TimelineFilename)
	if err != nil {
		return false, nil
	}
	if raw == nil {
		// An absent key or an unsupported manifest cannot withdraw chapters.
		if manifest.Timeline != nil && *manifest.Timeline == "" &&
			(manifest.Schema == "" || manifest.Schema == LectureManifestSchema) {
			return false, l.Store.ReplaceTimeline(ctx, manifest.ID, nil)
		}
		return false, nil
	}
	chapters := ParseTimeline(string(raw))
	if len(chapters) == 0 {
		return false, nil
	}
	return true, l.Store.ReplaceTimeline(ctx, manifest.ID, chapters)
}

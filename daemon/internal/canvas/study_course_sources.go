package canvas

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"path"
	"strings"
	"unicode/utf16"
	"unicode/utf8"

	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

// Text spans are half-open UTF-16 offsets in the indexed representation.
// Page=0 deliberately means excerpt, not an inferred original page.
type StudyCourseSource struct {
	VideoPath      string `json:"video_path,omitempty"`
	ID             string `json:"id"`
	Path           string `json:"path"`
	LectureID      string `json:"lecture_id"`
	Lecture        string `json:"lecture"`
	Label          string `json:"label"`
	Kind           string `json:"kind"`
	Availability   string `json:"availability"`
	Representation string `json:"representation"`
	OffsetUnit     string `json:"offset_unit"`
	Offset         int    `json:"offset"`
	End            int    `json:"end"`
	NextOffset     int    `json:"next_offset,omitempty"`
	Fingerprint    string `json:"fingerprint,omitempty"`
	Snippet        string `json:"snippet,omitempty"`
	Text           string `json:"text,omitempty"`
	Page           int    `json:"page,omitempty"`
	TimeStartMs    int64  `json:"time_start_ms,omitempty"`
	TimeEndMs      int64  `json:"time_end_ms,omitempty"`
}

type StudySourceRead struct {
	Source StudyCourseSource `json:"source"`
	Offset int               `json:"offset"`
	Limit  int               `json:"limit"`
}

func TextUnits(s string) int {
	n := 0
	for _, r := range s {
		n += utf16.RuneLen(r)
	}
	return n
}

func UTF16Range(text string, start, limit int) (string, int, int, error) {
	units := utf16.Encode([]rune(text))
	split := func(i int) bool { return i < len(units) && units[i] >= 0xdc00 && units[i] <= 0xdfff }
	if start < 0 || start > len(units) || split(start) || limit < 0 {
		return "", 0, 0, ErrStudyInvalid
	}
	end := start + min(len(units)-start, limit)
	if split(end) {
		end--
	}
	if end == start && start < len(units) {
		return "", 0, 0, ErrStudyInvalid
	}
	return string(utf16.Decode(units[start:end])), end, len(units), nil
}

func CatalogStudySource(it CatalogItem) StudyCourseSource {
	return StudyCourseSource{ID: StudyHash(it.Path), Path: it.Path, LectureID: it.LectureID, Lecture: it.Lecture, Label: it.Name, Kind: it.FileType, Availability: "unparsed", OffsetUnit: "utf16"}
}

const StudySourceByteLimit = 32 << 20

func ReadBoundedStudyFile(ctx context.Context, root *os.Root, rel string) ([]byte, error) {
	if path.Clean(rel) != rel {
		return nil, ErrStudyInvalid
	}
	f, e := CourseFileOpen(root, rel)
	if errors.Is(e, os.ErrNotExist) {
		return nil, ErrStudyInvalid
	}
	if e != nil {
		return nil, e
	}
	defer f.Close()
	return ReadMaterialBytes(ctx, f, StudySourceByteLimit)
}

// Conversations may retain stale evidence; shape is validated on save and the
// actual file is revalidated on click. Never reject history just for aging.
func ValidateStudyCitations(raw json.RawMessage) error {
	if len(raw) == 0 {
		return nil
	}
	var result struct {
		Citations []struct {
			ID     string            `json:"id"`
			Number int               `json:"number"`
			Label  string            `json:"label"`
			Source StudyCourseSource `json:"source"`
		} `json:"citations"`
	}
	if json.Unmarshal(raw, &result) != nil {
		return ErrStudyInvalid
	}
	if len(result.Citations) > 20 {
		return ErrStudyLimit
	}
	seen := map[string]bool{}
	for _, c := range result.Citations {
		if !ValidStudyID(c.ID) || seen[c.ID] || c.Number < 1 || len(c.Label) > 2000 || !validStudyCourseSource(c.Source) {
			return ErrStudyInvalid
		}
		seen[c.ID] = true
	}
	return nil
}

func validStudyCourseSource(s StudyCourseSource) bool {
	return len(s.Fingerprint) == 64 && s.OffsetUnit == "utf16" && s.Offset >= 0 && s.End > s.Offset && s.End-s.Offset <= 12000 && (s.Text == "" || TextUnits(s.Text) == s.End-s.Offset) &&
		s.Path != "" && path.Clean(s.Path) == s.Path && !strings.HasPrefix(s.Path, "/") && !strings.HasPrefix(s.Path, "../")
}

func (l *Service) studyCourseCatalog(ctx context.Context, lecture string) ([]CatalogItem, error) {
	lec, e := l.Store.Lecture(ctx, lecture)
	if e != nil {
		return nil, e
	}
	return l.CourseCatalog(ctx, lec.CourseID)
}

func (l *Service) ReadStudyCourseSource(ctx context.Context, lecture string, q StudySourceRead) (StudyCourseSource, error) {
	var out StudyCourseSource
	if q.Offset < 0 || q.Limit < 0 {
		return out, ErrStudyInvalid
	}
	items, err := l.studyCourseCatalog(ctx, lecture)
	if err != nil {
		return out, err
	}
	item, ok := LookupCourseFile(items, l.courses.CurrentCoursewarePath(ctx, q.Source.Path))
	if !ok {
		return out, ErrStudyInvalid
	}
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return out, err
	}
	defer root.Close()
	source, _, err := l.ReadCatalogStudySource(ctx, root, item, items, q)
	return source, err
}

// The caller resolves and checks the catalog scope. The original hash is also
// the file version returned by the course material inspector.
func (l *Service) ReadCatalogStudySource(ctx context.Context, root *os.Root, item CatalogItem, items []CatalogItem, q StudySourceRead) (StudyCourseSource, string, error) {
	if q.Limit == 0 || q.Limit > 12000 {
		q.Limit = 12000
	}
	out := CatalogStudySource(item)
	var text, pageBytes []byte
	var blocks PageIndex
	var originalHash string
	switch item.FileType {
	case "txt", "md", "srt", "vtt", "csv", "c", "h", "py":
		out.Representation = "file_text"
		var err error
		text, err = ReadBoundedStudyFile(ctx, root, item.Path)
		if err != nil {
			return out, "", err
		}
	default:
		out.Representation = "parsed_markdown"
		found := false
		assets, err := l.courses.Courseware(ctx, item.LectureID)
		if err != nil {
			return out, "", err
		}
		for _, a := range assets {
			if a.Path != item.Path {
				continue
			}
			m := CoursewareInfo(a)
			f, inputHash, err := m.OpenParsedMarkdown(ctx, root, a.Path)
			if errors.Is(err, ErrCoursewareUnparsed) || errors.Is(err, ErrCoursewareUnverified) {
				break
			}
			if err != nil {
				return out, "", err
			}
			text, err = ReadMaterialBytes(ctx, f, StudySourceByteLimit)
			f.Close()
			if err != nil {
				return out, "", err
			}
			blocks, pageBytes = m.readPageIndex(ctx, root, a.Path, StudySourceByteLimit)
			originalHash = inputHash
			found = true
			break
		}
		if !found {
			return out, "", nil
		}
	}
	if !utf8.Valid(text) {
		return out, "", ErrStudyInvalid
	}
	textHash := vault.MaterialHash(text)
	if out.Representation == "file_text" {
		originalHash = textHash
	}
	out.Fingerprint = StudyHash(originalHash + "/" + textHash + "/" + vault.MaterialHash(pageBytes))
	if q.Source.Fingerprint != "" && q.Source.Fingerprint != out.Fingerprint {
		return out, "", ErrStudyConflict
	}
	out.Availability = "readable"
	chunk, end, size, err := UTF16Range(string(text), q.Offset, q.Limit)
	if err != nil {
		return out, "", err
	}
	out.Offset, out.End, out.Text = q.Offset, end, chunk
	// Only a complete, unambiguous parse block may supply an exact page. Partial
	// prefixes and image filenames are never page evidence.
	exact := strings.TrimSpace(out.Text)
	matchedPage := 0
	ambiguous := false
	if len([]rune(exact)) >= 12 {
		for _, block := range blocks {
			if strings.TrimSpace(block.Text) == exact {
				if matchedPage != 0 && matchedPage != block.Page+1 {
					ambiguous = true
				}
				matchedPage = block.Page + 1
			}
		}
	}
	if !ambiguous {
		out.Page = matchedPage
	}
	if end < size {
		out.NextOffset = end
	}
	// Bound every verified sentence in the excerpt, not only the search hit.
	// Repeated text cannot establish a unique transcript time.
	if item.Category == "transcript" {
		segs, e := l.Store.Segments(ctx, item.LectureID, 0, 0)
		if e != nil {
			return out, "", e
		}
		matched := false
		for _, seg := range segs {
			if seg.Text == "" || !strings.Contains(out.Text, seg.Text) || strings.Count(string(text), seg.Text) != 1 {
				continue
			}
			at := strings.Index(string(text), seg.Text)
			start := TextUnits(string(text[:at]))
			stop := start + TextUnits(seg.Text)
			if start < q.Offset || stop > end {
				continue
			}
			if !matched || seg.StartMs < out.TimeStartMs {
				out.TimeStartMs = seg.StartMs
			}
			out.TimeEndMs = max(out.TimeEndMs, seg.EndMs)
			matched = true
		}
		if matched {
			for _, candidate := range items {
				if candidate.LectureID == item.LectureID && candidate.Category == "video" {
					out.VideoPath = candidate.Path
					break
				}
			}
		}
	}
	if q.Source.Fingerprint != "" && q.Source.VideoPath != out.VideoPath {
		return out, "", ErrStudyConflict
	}
	return out, originalHash, nil
}

func (l *Service) ResolveStudyCourseSource(ctx context.Context, lecture string, q StudySourceRead) (StudyCourseSource, error) {
	if q.Source.Fingerprint == "" || q.Source.End <= q.Source.Offset {
		return StudyCourseSource{}, ErrStudyInvalid
	}
	q.Offset = q.Source.Offset
	q.Limit = q.Source.End - q.Source.Offset
	if q.Limit > 12000 {
		return StudyCourseSource{}, ErrStudyInvalid
	}
	out, e := l.ReadStudyCourseSource(ctx, lecture, q)
	if e == nil && (out.Availability != "readable" || out.End != q.Source.End) {
		return out, ErrStudyConflict
	}
	return out, e
}

func (l *Service) SearchStudyCourseSources(ctx context.Context, lecture, query string) ([]StudyCourseSource, error) {
	if len([]rune(query)) > 500 {
		return nil, ErrStudyInvalid
	}
	lec, e := l.Store.Lecture(ctx, lecture)
	if e != nil {
		return nil, e
	}
	items, e := l.studyCourseCatalog(ctx, lecture)
	if e != nil {
		return nil, e
	}
	root, e := os.OpenRoot(l.Root)
	if e != nil {
		return nil, e
	}
	defer root.Close()
	byPath := map[string]CatalogItem{}
	for _, it := range items {
		byPath[it.Path] = it
	}
	out := []StudyCourseSource{}
	seen := map[string]bool{}
	add := func(s StudyCourseSource) {
		if len(out) < 12 && !seen[s.ID] {
			seen[s.ID] = true
			out = append(out, s)
		}
	}
	lectures, e := l.Store.Lectures(ctx, lec.CourseID)
	if e != nil {
		return nil, e
	}
	ids := []string{}
	for _, v := range lectures {
		ids = append(ids, v.ID)
	}
	if strings.TrimSpace(query) != "" {
		hits, e := l.SearchCourseware(ctx, ids, query, 12)
		if e != nil {
			return nil, e
		}
		for _, h := range hits {
			if it, ok := byPath[h.File]; ok {
				s := CatalogStudySource(it)
				s.Offset = h.Offset
				s.Snippet = h.Snippet
				s.Availability = "parsed"
				s.Representation = "parsed_markdown"
				add(s)
			}
		}
		hits2, e := l.Store.Search(ctx, query, lec.CourseID, 12)
		if e != nil {
			return nil, e
		}
		for _, h := range hits2 {
			for _, it := range items {
				if (h.Kind == "segment" && it.LectureID == h.LectureID && it.Category == "transcript" && it.FileType == "md") || (h.Kind == "note" && it.NoteID == h.NoteID) {
					s := CatalogStudySource(it)
					s.TimeStartMs = h.StartMs
					if h.Kind == "segment" {
						segs, _ := l.Store.Segments(ctx, it.LectureID, h.StartMs, h.StartMs+1)
						raw, err := ReadBoundedStudyFile(ctx, root, it.Path)
						if err != nil {
							continue
						}
						for _, seg := range segs {
							if seg.StartMs == h.StartMs {
								if at := strings.Index(string(raw), seg.Text); at >= 0 {
									s.Offset = TextUnits(string(raw[:at]))
								}
							}
						}
					}
					s.Snippet = h.Snippet
					s.Availability = "text"
					add(s)
				}
			}
		}
	}
	terms := SearchTerms(query)
	for _, it := range items {
		if len(out) >= 12 {
			break
		}
		if strings.Contains(it.Path, "/study-assets/") {
			continue
		}
		match := len(terms) == 0
		for _, term := range terms {
			if strings.Contains(strings.ToLower(it.Name), term) {
				match = true
			}
		}
		s := CatalogStudySource(it)
		switch it.FileType {
		case "txt", "md", "srt", "vtt", "csv", "c", "h", "py":
			b, err := ReadBoundedStudyFile(ctx, root, it.Path)
			if err != nil || !utf8.Valid(b) {
				continue
			}
			text := string(b)
			for _, term := range terms {
				if idx := strings.Index(strings.ToLower(text), term); idx >= 0 {
					match = true
					s.Offset = TextUnits(strings.ToLower(text)[:idx])
					break
				}
			}
			s.Availability = "text"
			s.Snippet, _, _, _ = UTF16Range(text, s.Offset, 350)
		}
		if match {
			add(s)
		}
	}
	return out, nil
}

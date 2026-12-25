package canvas

import (
	"context"
	"errors"
	"os"
	"path"
	"regexp"
	"sort"
	"strings"
	"unicode"
)

func Squash(s string) string {
	return strings.Map(func(r rune) rune {
		if unicode.IsSpace(r) || unicode.IsPunct(r) || unicode.IsSymbol(r) {
			return -1
		}
		return unicode.ToLower(r)
	}, s)
}

// Use only the matched block. Neighbouring text and images in the
// discovery snippet can come from other pages of the same document.
func (p PageIndex) Find(block string, imgs []string) int {
	page := 0
	for _, img := range imgs {
		for _, it := range p {
			if it.Img == "" || path.Base(it.Img) != path.Base(img) {
				continue
			}
			if page != 0 && page != it.Page+1 {
				return 0
			}
			page = it.Page + 1
		}
	}
	if page != 0 {
		return page
	}
	s := Squash(block)
	for _, it := range p {
		t := Squash(it.Text)
		if len([]rune(t)) < 6 || !strings.Contains(s, t) {
			continue
		}
		if page != 0 && page != it.Page+1 {
			return 0
		}
		page = it.Page + 1
	}
	return page
}

// CoursewareHit is a passage of parsed courseware that matches a search.
type CoursewareHit struct {
	LectureID string   `json:"lecture_id"`
	File      string   `json:"file"` // courseware asset path
	Name      string   `json:"name"`
	Offset    int      `json:"offset"`         // rune offset into full.md
	Page      int      `json:"page,omitempty"` // 1-based, when MinerU reported pages
	Snippet   string   `json:"snippet"`
	Images    []string `json:"images,omitempty"` // library-relative, near the passage
	score     int
	matched   string // the original block, without context from nearby pages
}

var mdImage = regexp.MustCompile(`!\[[^\]]*\]\(([^)\s]+)\)`)

// SearchCourseware finds passages in the parsed courseware of the given
// lectures. Query words are matched case-insensitively; passages with more
// distinct words rank first.
func (l *Service) SearchCourseware(ctx context.Context, lectureIDs []string, query string, limit int) ([]CoursewareHit, error) {
	terms := SearchTerms(query)
	if len(terms) == 0 {
		return []CoursewareHit{}, nil
	}
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	hits := []CoursewareHit{}
	for _, id := range lectureIDs {
		as, err := l.courses.Courseware(ctx, id)
		if err != nil {
			return nil, err
		}
		for _, a := range as {
			m := CoursewareInfo(a)
			f, err := m.OpenVerifiedMarkdown(root, a.Path)
			if err != nil {
				continue
			}
			b, err := ReadMaterialBytes(ctx, f, 0)
			f.Close()
			if err != nil {
				if ctx.Err() != nil {
					return nil, ctx.Err()
				}
				continue
			}
			matches := SearchBlocks(string(b), terms)
			if len(matches) == 0 {
				continue
			}
			if _, err := m.checkParseInput(ctx, root, a.Path); err != nil {
				if ctx.Err() != nil {
					return nil, ctx.Err()
				}
				if errors.Is(err, ErrCoursewareStale) || errors.Is(err, ErrCoursewareUnverified) || errors.Is(err, os.ErrNotExist) {
					continue
				}
				return nil, err
			}
			pages, _ := m.readPageIndex(ctx, root, a.Path, 0)
			if err := ctx.Err(); err != nil {
				return nil, err
			}
			for _, h := range matches {
				h.LectureID, h.File, h.Name = id, a.Path, m.Name
				dir := path.Dir(m.Parse.MD)
				for i, img := range h.Images {
					h.Images[i] = path.Clean(path.Join(dir, img))
				}
				h.Page = pages.Find(h.matched, localMarkdownImages(h.matched))
				h.matched = "" // avoid retaining the entire parse through a string slice
				hits = append(hits, h)
			}
		}
	}
	sort.SliceStable(hits, func(i, j int) bool { return hits[i].score > hits[j].score })
	if limit > 0 && len(hits) > limit {
		hits = hits[:limit]
	}
	return hits, nil
}

func SearchTerms(q string) []string {
	var out []string
	for _, t := range strings.FieldsFunc(strings.ToLower(q), func(r rune) bool {
		return unicode.IsSpace(r) || strings.ContainsRune(",，。;；、|/", r)
	}) {
		if len([]rune(t)) >= 1 {
			out = append(out, t)
		}
	}
	return out
}

type block struct {
	start int // rune offset
	text  string
}

func localMarkdownImages(block string) []string {
	var imgs []string
	for _, m := range mdImage.FindAllStringSubmatch(block, -1) {
		if !strings.Contains(m[1], "://") {
			imgs = append(imgs, m[1])
		}
	}
	return imgs
}

// SearchBlocks scores blank-line separated blocks; a hit carries its block
// with the neighbours for context, and the images among them.
func SearchBlocks(md string, terms []string) []CoursewareHit {
	var blocks []block
	off := 0
	for _, part := range strings.Split(md, "\n\n") {
		if strings.TrimSpace(part) != "" {
			blocks = append(blocks, block{off, part})
		}
		off += TextUnits(part) + 2
	}
	var hits []CoursewareHit
	for i, b := range blocks {
		low := strings.ToLower(b.text)
		distinct, count := 0, 0
		for _, t := range terms {
			if n := strings.Count(low, t); n > 0 {
				distinct++
				count += n
			}
		}
		if distinct == 0 {
			continue
		}
		from, to := max(i-1, 0), min(i+2, len(blocks))
		var parts, imgs []string
		for _, nb := range blocks[from:to] {
			parts = append(parts, nb.text)
			imgs = append(imgs, localMarkdownImages(nb.text)...)
		}
		snippet := []rune(strings.Join(parts, "\n\n"))
		if len(snippet) > 900 {
			snippet = append(snippet[:900], '…')
		}
		hits = append(hits, CoursewareHit{matched: b.text, Offset: b.start, Snippet: string(snippet), Images: imgs, score: distinct*100 + min(count, 50)})
	}
	return hits
}

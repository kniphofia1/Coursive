package canvas

import (
	"context"
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"path"
	"slices"
	"sort"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/store"
)

// UnifiedSearch searches canvas cards, transcripts, notes, course material
// names and the text of parsed courseware. Cards on the canvas come first,
// then hits in its course, or pack.
func (l *Service) UnifiedSearch(ctx context.Context, q, canvas, pack string, limit int) ([]store.UnifiedHit, error) {
	return l.search(ctx, q, canvas, pack, limit, nil, nil)
}

func (l *Service) ScopedUnifiedSearch(ctx context.Context, q, canvas, pack string, kinds []string, limit int) ([]store.UnifiedHit, error) {
	summary, err := l.CanvasSummaryOf(ctx, canvas)
	if err != nil {
		return nil, err
	}
	courses := append([]string{}, summary.PackIDs...)
	if pack != "" {
		if !slices.Contains(courses, pack) {
			return []store.UnifiedHit{}, nil
		}
		courses = []string{pack}
	}
	return l.search(ctx, q, canvas, pack, limit, courses, kinds)
}

func (l *Service) search(ctx context.Context, q, canvas, pack string, limit int, courses, kinds []string) ([]store.UnifiedHit, error) {
	q = strings.TrimSpace(q)
	if len(q) > 1024 || limit < 0 || limit > 200 {
		return nil, ErrStudyLimit
	}
	if q == "" {
		return []store.UnifiedHit{}, nil
	}
	if limit == 0 {
		limit = 40
	}
	if canvas != "" && pack == "" {
		s, err := l.CanvasSummaryOf(ctx, canvas)
		if err != nil {
			return nil, err
		}
		if len(s.PackIDs) > 0 {
			pack = s.PackIDs[0]
		}
	}
	hits, err := l.Store.SearchInScope(ctx, q, pack, limit, courses, kinds)
	if err != nil {
		return nil, err
	}
	allowed, _ := json.Marshal(courses)
	rows, err := l.Store.DB.QueryContext(ctx, `SELECT DISTINCT l.id,l.course_id FROM assets a JOIN lectures l ON l.id=a.lecture_id
 WHERE a.kind='courseware' AND json_extract(a.meta_json,'$.parse.state')='done' AND ? AND (?='null' OR l.course_id IN (SELECT value FROM json_each(?))) ORDER BY l.course_id=? DESC,l.begin_at DESC`, len(kinds) == 0 || slices.Contains(kinds, "courseware"), string(allowed), string(allowed), pack)
	if err != nil {
		return nil, err
	}
	var ids []string
	course := map[string]string{}
	for rows.Next() {
		var id, c string
		if err = rows.Scan(&id, &c); err != nil {
			rows.Close()
			return nil, err
		}
		ids, course[id] = append(ids, id), c
	}
	rows.Close()
	if err = rows.Err(); err != nil {
		return nil, err
	}
	text, err := l.SearchCourseware(ctx, ids, q, limit)
	if err != nil {
		return nil, err
	}
	// A passage replaces the bare name hit for the same file.
	found := map[string]bool{}
	for _, h := range text {
		found[h.File] = true
	}
	out := hits[:0]
	for _, h := range hits {
		if h.Kind != "courseware" || !found[h.Path] {
			out = append(out, h)
		}
	}
	for _, h := range text {
		tier := 4
		if course[h.LectureID] == pack {
			tier = 3
		}
		snippet := []rune(h.Snippet)
		out = append(out, store.UnifiedHit{Kind: "courseware", Tier: tier, PackID: course[h.LectureID], LectureID: h.LectureID, Path: h.File, Title: h.Name, Snippet: string(snippet[:min(len(snippet), 180)]), Page: h.Page, Offset: h.Offset})
	}
	var cards []store.UnifiedHit
	if len(kinds) == 0 || slices.Contains(kinds, "card") {
		cards, err = l.searchCanvasCards(ctx, q, canvas, pack, courses != nil)
	}
	if err != nil {
		return nil, err
	}
	out = append(cards, out...)
	sort.SliceStable(out, func(i, j int) bool { return out[i].Tier < out[j].Tier })
	return out[:min(limit, len(out))], nil
}

// ShelfSearch supplements the global index with names of originals imported
// directly into folders. Scoped searches retain their existing grants.
func (l *Service) ShelfSearch(ctx context.Context, q string, limit int) ([]store.UnifiedHit, error) {
	hits, err := l.UnifiedSearch(ctx, q, "", "", limit)
	q = strings.ToLower(strings.TrimSpace(q))
	if err != nil || q == "" {
		return hits, err
	}
	if limit == 0 {
		limit = 40
	}
	courses, err := l.Store.Courses(ctx)
	if err != nil {
		return nil, err
	}
	g := l.Native.Snapshot()
	library, err := os.OpenRoot(l.Root)
	if err != nil {
		return nil, err
	}
	defer library.Close()
	var files []store.UnifiedHit
	scan := func(root, pack string) error {
		folder, err := OpenMaterialDirectory(library, root)
		if errors.Is(err, os.ErrNotExist) {
			return nil
		}
		if err != nil {
			return err
		}
		defer folder.Close()
		return fs.WalkDir(folder.FS(), ".", func(rel string, d fs.DirEntry, err error) error {
			if err != nil {
				return err
			}
			if err = ctx.Err(); err != nil {
				return err
			}
			if rel == "." {
				return nil
			}
			if !ValidMaterialPath(rel, false) || d.Type()&os.ModeSymlink != 0 {
				if d.IsDir() {
					return fs.SkipDir
				}
				return nil
			}
			if d.Type().IsRegular() && strings.Contains(strings.ToLower(d.Name()), q) {
				files = append(files, store.UnifiedHit{Kind: "courseware", Tier: 4, PackID: pack, Title: d.Name(), Path: path.Join(root, rel)})
				if len(files) >= limit {
					return fs.SkipAll
				}
			}
			return nil
		})
	}
	if err = scan(g.Personal().Dir()+"/materials", ""); err != nil {
		return nil, err
	}
	for _, c := range courses {
		if len(files) >= limit {
			break
		}
		space, _ := g.Course(c.ID)
		state := space.State
		if c.Hidden || (state != "" && state != "active" && space.MergedInto == "") || !strings.HasPrefix(c.Dir, "spaces/") || !ValidMaterialPath(c.Dir, false) {
			continue
		}
		if err = scan(path.Join(c.Dir, "materials"), c.ID); err != nil {
			return nil, err
		}
	}
	hits = append(files, hits...)
	return hits[:min(limit, len(hits))], nil
}

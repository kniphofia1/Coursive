package canvas

import (
	"context"
	"os"
	"path"
	"strings"
)

type DrawerCourseResource struct {
	Kind    string `json:"kind"`
	Lecture string `json:"lecture_id"`
	Title   string `json:"title"`
	Path    string `json:"path,omitempty"`
}

func (l *Service) DrawerCourseResources(ctx context.Context, canvas, query string) ([]DrawerCourseResource, error) {
	c, e := l.CanvasSummaryOf(ctx, canvas)
	if e != nil {
		return nil, e
	}
	out := []DrawerCourseResource{}
	if len(query) > 512 {
		return nil, ErrStudyInvalid
	}
	for _, course := range c.PackIDs {
		rows, e := l.Store.DB.QueryContext(ctx, `SELECT kind, lecture_id, title, path FROM (
    SELECT 'lesson' kind,id lecture_id,title,'' path FROM lectures WHERE course_id=?
    UNION ALL
    SELECT 'courseware',a.lecture_id,COALESCE(NULLIF(json_extract(a.meta_json,'$.name'),''),a.path),a.path
    FROM assets a JOIN lectures l ON l.id=a.lecture_id WHERE l.course_id=? AND a.kind='courseware'
    AND (lower(a.path) LIKE '%.pdf' OR lower(a.path) LIKE '%.ppt' OR lower(a.path) LIKE '%.pptx')
  ) WHERE instr(lower(title || ' ' || path),lower(?))>0 ORDER BY kind,title,lecture_id LIMIT ?`, course, course, query, 24-len(out))
		if e != nil {
			return nil, e
		}
		for rows.Next() {
			var res DrawerCourseResource
			if err := rows.Scan(&res.Kind, &res.Lecture, &res.Title, &res.Path); err != nil {
				rows.Close()
				return nil, err
			}
			res.Title = ManifestLabel(path.Base(res.Title))
			out = append(out, res)
		}
		err := rows.Err()
		rows.Close()
		if err != nil {
			return nil, err
		}
		if len(out) == 24 {
			break
		}
	}
	return out, nil
}

// Open only a registered original in the lecture's own course directory.
func (l *Service) OpenDrawerCourseware(ctx context.Context, lecture, rel string) (*os.File, error) {
	a, e := l.Store.CoursewareAt(ctx, lecture, rel)
	if e != nil {
		return nil, e
	}
	lec, e := l.Store.Lecture(ctx, lecture)
	if e != nil {
		return nil, e
	}
	course, e := l.Store.Course(ctx, lec.CourseID)
	if e != nil {
		return nil, e
	}
	if !HasCleanCoursePath(course, a.Path) || !strings.HasPrefix(course.Dir, "spaces/") {
		return nil, ErrStudyInvalid
	}
	root, e := os.OpenRoot(l.Root)
	if e != nil {
		return nil, e
	}
	defer root.Close()
	return openRegularPath(root, a.Path)
}

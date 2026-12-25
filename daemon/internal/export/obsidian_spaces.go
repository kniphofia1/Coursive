package export

import (
	"cmp"
	"fmt"
	"path"
	"sort"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/portable"
	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

// Export names are derived from display metadata. Storage keys are stable
// even when the learner renames a course or a canvas.
type markdownNames struct {
	courses  map[string]string
	lectures map[string]string
	roots    map[string]string
}

func (e *obsidianExport) buildNames(courses []store.Course) error {
	e.names = markdownNames{map[string]string{}, map[string]string{}, map[string]string{}}
	used := map[string]bool{}
	choose := func(name, id string) string {
		key := strings.ToLower(name)
		if used[key] {
			name += " (" + canvas.StudyHash(id)[:10] + ")"
		}
		used[strings.ToLower(name)] = true
		return name
	}
	g := e.lib.Native.Snapshot()
	for _, c := range courses {
		s, ok := g.Course(c.ID)
		if !ok {
			continue
		}
		title := s.Title
		if c.Alias != "" {
			title = c.Alias
		}
		folder := choose(portable.Sanitize(title, "课程"), s.ID)
		e.names.courses[c.ID] = folder
		e.names.roots[s.Dir()] = folder + "/" + notesFolder
		lectures, err := e.lib.Store.Lectures(e.ctx, c.ID)
		if err != nil {
			return err
		}
		for _, x := range lectures {
			if x.Dir == "" {
				continue
			}
			label := choose(folder+"/"+e.lib.LectureDirName(x), x.ID)
			e.names.lectures[x.ID] = strings.TrimPrefix(label, folder+"/")
			e.names.roots[x.Dir] = folder + "/" + notesFolder + "/" + e.names.lectures[x.ID]
		}
	}
	return nil
}
func (n markdownNames) place(rel string) string {
	target, base := looseNotesFolder, ""
	for dir, folder := range n.roots {
		if len(dir) > len(base) && strings.HasPrefix(rel, dir+"/") {
			base, target = dir, folder
		}
	}
	tail := strings.TrimPrefix(rel, base+"/")
	return path.Join(target, filesFolder, tail)
}
func (n markdownNames) note(item store.Note) string {
	course := n.courses[item.CourseID]
	if course == "" {
		return looseNotesFolder
	}
	lesson := n.lectures[item.LectureID]
	if lesson == "" {
		lesson = courseNotesFolder
	}
	return path.Join(course, notesFolder, lesson)
}
func (n markdownNames) transcript(x store.Lecture) string {
	return path.Join(n.courses[x.CourseID], transcriptsFolder, n.lectures[x.ID]+".md")
}

func (e *obsidianExport) canvasPages(index *strings.Builder) error {
	g := e.lib.Native.Snapshot()
	ids := make([]string, 0, len(g.Canvases))
	for id := range g.Canvases {
		ids = append(ids, id)
	}
	sort.Strings(ids)
	heading := false
	for _, id := range ids {
		if err := e.ctx.Err(); err != nil {
			return err
		}
		b := g.Canvases[id]
		s := g.Spaces[b.SpaceID]
		if s.State == "trashed" {
			continue
		}
		course, _ := e.lib.SpaceCourse(s.ID)
		if course != "" && !e.scope.Course(course) {
			continue
		}
		exists, err := canvas.HasCanvas(e.src, b.Dir(s))
		if err != nil {
			return err
		}
		if !exists {
			continue
		}
		d, err := canvas.ReadStudy(e.src, b.Dir(s))
		if err != nil {
			return err
		}
		folder := e.names.courses[course]
		if folder == "" {
			folder = portable.Sanitize(s.Title, "个人空间")
		}
		page := path.Join(folder, "画布", portable.Sanitize(b.Title, canvas.UntitledCanvas)+" ("+b.Key[len(b.Key)-12:]+").md")
		var body strings.Builder
		body.WriteString(frontMatter([][2]string{{"title", b.Title}, {"canvasId", id}, {"spaceId", b.SpaceID}}, "coursive/canvas"))
		fmt.Fprintf(&body, "# %s\n", b.Title)
		sort.SliceStable(d.Objects, func(i, j int) bool {
			a, b := d.Objects[i], d.Objects[j]
			if a.Y != b.Y {
				return a.Y < b.Y
			}
			if a.X != b.X {
				return a.X < b.X
			}
			return a.ID < b.ID
		})
		for _, card := range d.Objects {
			text := strings.TrimSpace(canvas.StudyText(card))
			if text == "" {
				continue
			}
			fmt.Fprintf(&body, "\n## [%s](%s)\n\n%s\n", cmp.Or(card.Title, "卡片"), spaces.URI("canvas", b.ID, card.ID), e.conv.Markdown(text, portable.Doc{Path: page}))
		}
		if err = e.put(page, body.String()); err != nil {
			return err
		}
		if !heading {
			index.WriteString("\n## 画布\n\n")
			heading = true
		}
		fmt.Fprintf(index, "- %s\n", link(b.Title, indexPage, page))
	}
	return nil
}

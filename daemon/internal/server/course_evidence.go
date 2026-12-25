package server

import (
	"context"
	"fmt"

	board "github.com/walkerkiller/coursive/daemon/internal/canvas"
)

// Bind a catalog read to the same session, canvas and verifier used by
// material and transcript reads. The model never supplies an anchor.
func (s *Server) coursePassage(ctx context.Context, canvas string, input catalogInput) (board.StudyCourseSource, evidenceRead, error) {
	var empty board.StudyCourseSource
	p := evidenceRead{Tool: "read_course_source", Canvas: canvas, Args: input}
	lec, e := s.St.Lecture(ctx, input.Lecture)
	if e != nil {
		return empty, p, e
	}
	if e = s.checkCourse(ctx, canvas, lec.CourseID); e != nil {
		return empty, p, e
	}
	q := board.StudySourceRead{Offset: input.Offset, Limit: input.Limit, Source: board.StudyCourseSource{Path: input.Path}}
	src, e := s.Lib.Boards.ReadStudyCourseSource(ctx, input.Lecture, q)
	if e != nil {
		return empty, p, e
	}
	if src.LectureID != input.Lecture || (input.ExpectedVersion != "" && input.ExpectedVersion != src.Fingerprint) {
		return empty, p, board.ErrStudyConflict
	}
	g := s.Lib.Native.Snapshot()
	a := board.StudyAnchor{WorkspaceID: canvas, SpaceID: g.Canvases[canvas].SpaceID, ObjectID: src.ID, SourceLectureID: src.LectureID, OriginalPath: src.Path, Kind: "text", Start: src.Offset, End: src.End, Fingerprint: src.Fingerprint, Page: src.Page, TimeStartMs: src.TimeStartMs, TimeEndMs: src.TimeEndMs}
	if src.Page > 0 {
		a.Kind = "pdf"
	}
	if src.TimeEndMs > src.TimeStartMs {
		a.Kind = "video"
	}
	for _, m := range g.Materials {
		if g.Spaces[m.SpaceID].Dir()+"/"+m.Path == src.Path {
			a.SpaceID = m.SpaceID
			a.MaterialID = m.ID
			break
		}
	}
	a.ID = "mcp-" + digest([]byte(fmt.Sprintf("%s|%s|%s|%d|%d", canvas, src.ID, src.Fingerprint, a.Start, a.End)))[:24]
	quote := []rune(src.Text)
	a.Quote = string(quote[:min(160, len(quote))])
	p.Version, p.Anchor = src.Fingerprint, a
	return src, p, nil
}

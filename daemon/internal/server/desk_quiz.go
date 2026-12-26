package server

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/url"
	"path"
	"slices"
	"strconv"
	"strings"

	board "github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

type deskQuizQuestion struct {
	store.QuizQuestion
	Token string `json:"source_token"`
}
type deskQuizWrite struct {
	Quiz     store.Quiz     `json:"quiz"`
	Evidence []evidenceRead `json:"evidence"`
}

func (s *Server) quizCourse(ctx context.Context, g appGrant, course, lecture string) (string, error) {
	if lecture != "" {
		l, e := s.St.Lecture(ctx, lecture)
		if e != nil {
			return "", apiError{404, "课时不存在"}
		}
		if course != "" && course != l.CourseID {
			return "", board.ErrStudyInvalid
		}
		course = l.CourseID
	}
	if course != "" {
		return course, s.checkCourse(ctx, g.Canvas, course)
	}
	c, e := s.Lib.Boards.CanvasSummaryOf(ctx, g.Canvas)
	if e != nil {
		return "", e
	}
	if len(c.PackIDs) == 1 {
		return c.PackIDs[0], nil
	}
	return "", nil
}
func (s *Server) quizTool(w http.ResponseWriter, r *http.Request, g appGrant, name string) (any, error) {
	ctx := r.Context()
	switch name {
	case "list_quizzes":
		var q struct {
			Course  string `json:"course_id"`
			Lecture string `json:"lecture_id"`
		}
		if e := deskBody(w, r, &q); e != nil {
			return nil, e
		}
		course, e := s.quizCourse(ctx, g, q.Course, q.Lecture)
		if e != nil {
			return nil, e
		}
		rows, e := s.St.Quizzes(ctx, course, q.Lecture)
		if e != nil {
			return nil, e
		}
		if course == "" {
			c, e := s.Lib.Boards.CanvasSummaryOf(ctx, g.Canvas)
			if e != nil {
				return nil, e
			}
			rows = slices.DeleteFunc(rows, func(q store.Quiz) bool { return q.CanvasID != g.Canvas && !slices.Contains(c.PackIDs, q.CourseID) })
		}
		return rows, nil
	case "read_quiz_results":
		var in struct {
			ID string `json:"quiz_id"`
		}
		if e := deskBody(w, r, &in); e != nil {
			return nil, e
		}
		q, e := s.scopedQuiz(ctx, g.Canvas, in.ID)
		if e != nil {
			return nil, e
		}
		attempts, e := s.St.QuizAttempts(ctx, q.ID)
		if e != nil {
			return nil, e
		}
		mistakes := []map[string]any{}
		for _, a := range attempts {
			for i, answer := range a.Answers {
				if i < len(q.Questions) && q.Questions[i].Answer != answer {
					mistakes = append(mistakes, map[string]any{"attempt_id": a.ID, "question_id": q.Questions[i].ID, "answer": answer, "correct_answer": q.Questions[i].Answer})
				}
			}
		}
		return map[string]any{"quiz": q, "best": q.Best, "attempts": attempts, "mistakes": mistakes}, nil
	}
	var in struct {
		Title      string             `json:"title"`
		Course     string             `json:"course_id"`
		Lecture    string             `json:"lecture_id"`
		Difficulty string             `json:"difficulty"`
		Questions  []deskQuizQuestion `json:"questions"`
		Request    string             `json:"request_id"`
	}
	if e := deskBody(w, r, &in); e != nil {
		return nil, e
	}
	course, e := s.quizCourse(ctx, g, in.Course, in.Lecture)
	if e != nil {
		return nil, e
	}

	write := deskQuizWrite{Quiz: store.Quiz{CanvasID: g.Canvas, Title: in.Title, Source: "agent", Difficulty: in.Difficulty, CourseID: course, LectureID: in.Lecture}}
	for _, row := range in.Questions {
		if s.draftDeskTools == nil && (row.Kind != "" || len(row.ReferencePoints) > 0) {
			return nil, board.ErrStudyInvalid
		}
		proof, e := s.bridge.proofs.lookup(g.Session, g.Task, g.Canvas, row.Token)
		if e != nil {
			return nil, e
		}
		if e = s.verifyQuizEvidence(ctx, proof); e != nil {
			return nil, e
		}
		q := row.QuizQuestion
		if q.Ref != "" {
			return nil, badRequest("题目出处由宿主生成")
		}
		q.Ref = quizEvidenceLink(proof)
		write.Quiz.Questions = append(write.Quiz.Questions, q)
		write.Evidence = append(write.Evidence, proof)
	}
	if e = store.ValidateQuiz(&write.Quiz); e != nil {
		return nil, quizErr(e)
	}
	return s.queueLocalWrite(ctx, g, name, in.Request, write)
}

func (s *Server) verifyQuizEvidence(ctx context.Context, p evidenceRead) error {
	text, e := s.verifyDeskRead(ctx, p)
	if e != nil {
		return e
	}
	switch p.Tool {
	case "read_material_page", "read_transcript", "read_material_passage":
		return nil
	case "source_slice":
		kind, id, e := s.Lib.Boards.ResolveCanvas(p.Canvas)
		if e != nil {
			return e
		}
		ctx, e = deskCtx(ctx, kind, id)
		if e != nil {
			return e
		}
		if p.ImageHash != "" {
			return nil
		}
		if p.Anchor.Kind == "pdf" && p.Anchor.Page > 0 && text != "" {
			d, e := s.Lib.Boards.StudyCanvas(ctx, id)
			if e != nil {
				return e
			}
			for _, card := range d.Objects {
				if card.ID != p.Anchor.ObjectID || card.Type != "pdfdoc" || card.Source == "" {
					continue
				}
				render := s.Lib.StudyPDFPage
				if kind == "notebook" {
					render = s.Lib.NotebookPDFPage
				}
				page, e := render(ctx, id, card.Source, p.Anchor.Page)
				if e != nil {
					return e
				}
				if strings.Contains(page.Text, text) {
					return nil
				}
			}
		}
		if kind == "lecture" && p.Anchor.ObjectID == "lecture" && p.Anchor.Kind == "video" && text != "" && p.Selection != nil && p.Selection.IncludeVideo {
			return nil
		}
	}
	return badRequest("每道题需要已读取的原始资料")
}
func quizEvidenceLink(p evidenceRead) string {
	if p.Tool == "read_transcript" {
		return fmt.Sprintf("coursive://lecture/%s?t=%d", url.PathEscape(p.Args.Lecture), p.Args.From/1000)
	}
	if p.Tool == "source_slice" {
		link := "coursive://canvas/" + url.PathEscape(p.Canvas) + "/" + url.PathEscape(p.Anchor.ObjectID)
		if p.Anchor.Kind == "video" {
			link += fmt.Sprintf("?start_ms=%d&end_ms=%d", p.Anchor.TimeStartMs, p.Anchor.TimeEndMs)
		}
		return link
	}
	q := url.Values{"sha256": {p.Version}}
	if p.Args.Lecture != "" {
		q.Set("lecture_id", p.Args.Lecture)
	}
	if p.Args.Path != "" {
		q.Set("file", p.Args.Path)
	}
	if p.Anchor.Page > 0 {
		q.Set("page", fmt.Sprint(p.Anchor.Page))
	}
	if p.Anchor.ObjectID != "" {
		q.Set("card", p.Anchor.ObjectID)
	}
	if p.Anchor.End > 0 {
		q.Set("start", fmt.Sprint(p.Anchor.Start))
		q.Set("end", fmt.Sprint(p.Anchor.End))
	}
	return "coursive://material/" + url.PathEscape(p.Canvas) + "?" + q.Encode()
}
func (s *Server) scopedQuiz(ctx context.Context, canvas, id string) (store.Quiz, error) {
	q, e := s.St.Quiz(ctx, id)
	if e != nil {
		return q, apiError{404, "测验不存在"}
	}
	if q.CanvasID == canvas {
		return q, nil
	}
	return q, s.checkCourse(ctx, canvas, q.CourseID)
}
func (s *Server) applyDeskQuiz(ctx context.Context, a *appAction) error {
	var w deskQuizWrite
	if e := json.Unmarshal(a.Input, &w); e != nil {
		return e
	}
	if e := s.checkCourse(ctx, a.Target, w.Quiz.CourseID); w.Quiz.CourseID != "" && e != nil {
		return e
	}
	for _, p := range w.Evidence {
		if e := s.verifyQuizEvidence(ctx, p); e != nil {
			return e
		}
	}
	q, _, e := s.Lib.Courses.SaveQuizOperation(ctx, digest([]byte(a.ID)), w.Quiz)
	if e != nil {
		return quizErr(e)
	}
	a.Receipt = map[string]any{"quiz_id": q.ID, "course_id": q.CourseID}
	if s.Bus != nil {
		s.quizzesChanged(q.ID)
	}
	return nil
}
func deskPracticeCard(q store.Quiz) board.StudyObject {
	c := board.StudyObject{Type: "practice", Title: q.Title, DocumentID: q.ID, Generation: "desk-quiz", W: board.QuizCardWidth, H: board.QuizCardHeight}
	for _, v := range q.Questions {
		var options []string
		for i, o := range v.Options {
			options = append(options, fmt.Sprintf("%c. %s", 'A'+i, o.Text))
		}
		if len(v.ReferencePoints) > 0 {
			c.Blocks = append(c.Blocks, board.StudyBlock{Type: "exercise", Text: v.Stem, Hint: v.Hint, Answer: strings.Join(v.ReferencePoints, "\n")})
			continue
		}
		c.Blocks = append(c.Blocks, board.StudyBlock{Type: "exercise", Text: v.Stem + "\n" + strings.Join(options, "\n"), Hint: v.Hint, Answer: v.Options[v.Answer].Text})
	}
	return c
}

// Opening a quiz citation re-reads the original through the same material
// boundary and verifies the persisted fingerprint before displaying anything.
func (s *Server) quizMaterialCitation(_ http.ResponseWriter, r *http.Request) (any, error) {
	q := r.URL.Query()
	canvas, file, want := q.Get("canvas"), q.Get("file"), q.Get("sha256")
	if len(want) != 64 || file == "" {
		return nil, board.ErrStudyInvalid
	}
	if _, _, e := s.Lib.Boards.ResolveCanvas(canvas); e != nil {
		return nil, e
	}
	if raw := q.Get("page"); raw != "" {
		page, e := strconv.Atoi(raw)
		if e != nil {
			return nil, board.ErrStudyInvalid
		}
		p, proof, e := s.drawerPage(r.Context(), canvas, q.Get("lecture_id"), file, page)
		if e != nil {
			return nil, e
		}
		if proof.Version != want {
			return nil, apiError{412, "资料已变更，请重新核对出处"}
		}
		return map[string]any{"page": page, "title": path.Base(file), "data": p.PNG, "text": p.Text}, nil
	}
	start, e := strconv.Atoi(q.Get("start"))
	if e != nil {
		return nil, board.ErrStudyInvalid
	}
	end, e := strconv.Atoi(q.Get("end"))
	if e != nil || end <= start || start < 0 {
		return nil, board.ErrStudyInvalid
	}
	_, text, e := s.readEvidence(r.Context(), canvas, "read_material_passage", catalogInput{Path: file, Offset: start, Limit: end - start, ExpectedVersion: want})
	if e != nil {
		return nil, e
	}
	return map[string]any{"title": path.Base(file), "text": text}, nil
}

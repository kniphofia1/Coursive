package server

import (
	"context"
	"errors"
	"io"
	"net/http"
	"path"
	"slices"
	"strconv"
	"strings"
	"time"
	"unicode"

	board "github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

// The host supplies the bound session, turn, run and visual policy separately
// from the model's arguments. A fresh run gets its own evidence lease on retries.
func (s *Server) drawerTool(w http.ResponseWriter, r *http.Request) (any, error) {
	canvas := r.PathValue("id")
	kind, id, err := s.Lib.Boards.ResolveCanvas(canvas)
	if err != nil {
		return nil, studyError(err)
	}
	ctx, err := deskCtx(r.Context(), kind, id)
	if err != nil {
		return nil, err
	}
	opts := r.URL.Query()
	session, turn, run := opts.Get("session"), opts.Get("turn"), opts.Get("run")
	if !validSessionID(session) || !validSessionID(turn) || !validSessionID(run) {
		return nil, badRequest("画布会话无效")
	}
	sessions, err := s.Data.CanvasSessions(canvas)
	if err != nil {
		return nil, err
	}
	if !slices.Contains(sessions, session) {
		return nil, apiError{403, "会话不属于此画布"}
	}
	task := drawerTask(canvas, session, turn)
	g := deskGrant{drawer: true, Kind: kind, ID: id, Task: task, Session: "drawer-" + digest([]byte(task+"|"+run)), Expires: time.Now().Add(4 * time.Minute)}
	name := r.PathValue("tool")
	visuals := opts.Get("visuals") == "1"
	switch name {
	case "read_course_source":
		var q board.StudySourceRead
		if err := deskBody(w, r, &q); err != nil {
			return nil, err
		}
		input := catalogInput{Lecture: q.Source.LectureID, Path: q.Source.Path, Offset: q.Offset, Limit: q.Limit, ExpectedVersion: q.Source.Fingerprint}
		source, proof, e := s.coursePassage(ctx, canvas, input)
		if e != nil {
			return nil, studyError(e)
		}
		if source.Availability != "readable" || source.Text == "" {
			return map[string]any{"source": source}, nil
		}
		token, e := s.bridge.proofs.issue(g.Session, g.Task, g.Expires, proof)
		if e != nil {
			return nil, e
		}
		return map[string]any{"source": source, "source_token": token, "anchor": proof.Anchor}, nil
	case "inspect_canvas_view":
		if !visuals || opts.Get("ink") != "1" {
			return nil, apiError{403, "本轮未启用手写查看"}
		}
		out, e := s.readDeskRegion(w, r, ctx, g)
		return out, studyError(e)
	case "propose":
		if opts.Get("edit") != "1" {
			return nil, apiError{403, "请先指定画布修改"}
		}
		drafts, e := s.Lib.Boards.DeskDrafts(ctx, id)
		if e != nil {
			return nil, studyError(e)
		}
		for _, d := range drafts {
			if d.ID == task {
				return drawerReceipt(d), nil
			}
		}
		g.Direct = opts.Get("auto_apply") == "1" && opts.Get("widget") != "1"
		out, e := s.stageDeskDraft(w, r, ctx, g)
		return out, studyError(e)
	case "create_canvas_quiz":
		if opts.Get("quiz") != "1" {
			return nil, apiError{403, "请先指定练习题"}
		}
		return s.drawerQuiz(ctx, w, r, canvas, g)
	}
	var q struct {
		Card     string `json:"card_id"`
		Offset   int    `json:"offset"`
		Limit    int    `json:"limit"`
		Query    string `json:"query"`
		Page     int    `json:"page"`
		Path     string `json:"path"`
		Lecture  string `json:"lecture_id"`
		Image    bool   `json:"include_image"`
		Revision int64  `json:"revision"`
	}
	if err = deskBody(w, r, &q); err != nil {
		return nil, err
	}
	if q.Offset < 0 || q.Offset > 7*24*3600000 || q.Limit < 0 || q.Limit > 3000 || q.Page < 0 || q.Page > 5000 || len(q.Query) > 512 {
		return nil, board.ErrStudyInvalid
	}
	var proof evidenceRead
	out := map[string]any{}
	switch name {
	case "list_canvas_cards", "list_canvas_annotations":
		doc, e := s.Lib.Boards.StudyCanvas(ctx, id)
		if e != nil {
			return nil, studyError(e)
		}
		if name == "list_canvas_cards" {
			result := s.deskCanvasMap(doc, g, q.Offset, strings.ToLower(strings.TrimSpace(q.Query)))
			end := q.Offset + len(result["cards"].([]map[string]any))
			if end < result["total"].(int) {
				result["next_offset"] = end
			}
			return result, nil
		}
		rows := deskAnnotations(doc)
		if q.Card != "" {
			if _, ok := visibleDesk(doc).cards[q.Card]; !ok {
				return nil, apiError{404, "可见卡片不存在"}
			}
			rows = slices.DeleteFunc(rows, func(row map[string]any) bool {
				if row["card_id"] == q.Card {
					return false
				}
				anchors, _ := row["anchors"].([]map[string]any)
				return !slices.ContainsFunc(anchors, func(a map[string]any) bool { return a["object_id"] == q.Card })
			})
		}
		start := min(q.Offset, len(rows))
		end := min(start+32, len(rows))
		for _, row := range rows[start:end] {
			if anchors, ok := row["anchors"].([]map[string]any); ok {
				row["anchors"] = anchors[:min(len(anchors), 8)]
				for _, a := range row["anchors"].([]map[string]any) {
					if quote, ok := a["quote"].(string); ok {
						a["quote"] = drawerExcerpt(quote, 160)
					}
				}
			}
			if t, ok := row["text"].(string); ok {
				row["text"] = drawerExcerpt(t, 1000)
			}
		}
		return map[string]any{"annotations": rows[start:end], "total": len(rows)}, nil
	case "list_workspace_materials":
		folder, e := s.Lib.Boards.BrowseDeskFolder(ctx, canvas, q.Path, q.Query)
		if e != nil {
			return nil, studyError(e)
		}
		start := min(q.Offset, len(folder.Items))
		end := min(start+40, len(folder.Items))
		resources, e := s.Lib.Boards.DrawerCourseResources(ctx, canvas, q.Query)
		if e != nil {
			return nil, studyError(e)
		}
		return map[string]any{"files": folder.Items[start:end], "total": len(folder.Items), "course": resources}, nil
	case "read_material_passage", "read_lesson_transcript":
		k := "read_material_passage"
		input := catalogInput{Path: q.Path, Offset: q.Offset, Limit: q.Limit}
		if name == "read_lesson_transcript" {
			k = "read_transcript"
			input = catalogInput{Lecture: q.Lecture, From: int64(q.Offset), To: int64(q.Offset) + 60000}
		}
		read, text, e := s.readEvidence(ctx, canvas, k, input)
		if e != nil {
			return nil, studyError(e)
		}
		proof = read
		out["source"] = board.StudyContextSource{ID: read.Anchor.ID, Label: path.Base(q.Path), Kind: read.Anchor.Kind, Text: text, Anchor: read.Anchor}
		if name == "read_lesson_transcript" {
			out["next_offset"] = input.To
		} else {
			out["next_offset"] = read.Anchor.End
		}
	case "read_canvas_card":
		doc, e := s.Lib.Boards.StudyCanvas(ctx, id)
		if e != nil {
			return nil, studyError(e)
		}
		card, ok := visibleDesk(doc).cards[q.Card]
		if !ok {
			return nil, badRequest("未找到可见卡片")
		}
		out["revision"] = doc.Revision
		if q.Page > 0 && card.Type != "pdfdoc" && (card.Type != "pdf" || card.Page != q.Page) {
			return nil, badRequest("卡片没有这一页")
		}
		if card.Type == "lecture" || card.Type == "video" && card.Generation == "desk-lecture" {
			lecture := card.DocumentID
			if card.Type == "lecture" && kind == "lecture" {
				lecture = id
			}
			read, text, e := s.readEvidence(ctx, canvas, "read_transcript", catalogInput{Lecture: lecture, From: int64(q.Offset), To: int64(q.Offset) + 60000})
			if e != nil {
				return nil, studyError(e)
			}
			proof = read
			out["source"] = board.StudyContextSource{ID: read.Anchor.ID, Label: card.Title, Kind: "video", Text: text, Anchor: read.Anchor}
			break
		}
		sel := board.StudyContextRequest{Revision: doc.Revision, Objects: []string{q.Card}, TextOffset: q.Offset}
		if q.Page > 0 {
			sel.ObjectPages = map[string]int{q.Card: q.Page}
		}
		data, e := s.Lib.Boards.StudyContext(ctx, id, sel)
		if errors.Is(e, board.ErrStudyConflict) {
			return nil, apiError{409, "画布在读取期间已更新，请再次调用 read_canvas_card"}
		}
		if e != nil {
			return nil, studyError(e)
		}
		if len(data.Sources) != 1 {
			return nil, badRequest("未找到可读的卡片内容")
		}
		src := data.Sources[0]
		if src.Anchor.Page > 0 {
			sel.ObjectPages = map[string]int{q.Card: src.Anchor.Page}
		}
		proof = evidenceRead{Tool: "source_slice", Canvas: canvas, Anchor: src.Anchor, Selection: &sel, Version: digest([]byte(src.Text))}
		if card.HeaderTitle != "" {
			src.Label = card.HeaderTitle
		}
		out["source"], out["visual_needed"] = src, src.Kind == "image" || (src.Kind == "pdfdoc" || src.Kind == "pdf") && sparseDrawerText(src.Text)
		if visuals && src.ImagePath != "" && (q.Image || out["visual_needed"] == true) {
			b, mime, e := s.drawerOriginalImage(ctx, id, src.ImagePath)
			if e != nil {
				return nil, studyError(e)
			}
			out["data"], out["mimeType"], proof.ImageHash = b, mime, digest(b)
		}
	case "read_material_page", "list_material_pages":
		if name == "list_material_pages" {
			q.Page = q.Offset + 1
		}
		page, p, e := s.drawerPage(ctx, canvas, q.Lecture, q.Path, q.Page)
		if e != nil {
			return nil, studyError(e)
		}
		out["count"], out["page"] = page.Count, q.Page
		if name == "list_material_pages" {
			pages := []int{}
			for i := q.Page; i <= min(page.Count, q.Page+31); i++ {
				pages = append(pages, i)
			}
			out["pages"] = pages
			return out, nil
		}
		proof = p
		out["source"] = board.StudyContextSource{ID: p.Anchor.ID, Label: path.Base(q.Path), Kind: "pdf", Anchor: p.Anchor, Text: drawerExcerpt(page.Text, 6000)}
		out["visual_needed"] = sparseDrawerText(page.Text)
		if visuals && (q.Image || out["visual_needed"] == true) {
			out["data"], out["mimeType"] = page.PNG, "image/png"
		}
	default:
		return nil, badRequest("未知画布工具")
	}
	token, e := s.bridge.proofs.issue(g.Session, g.Task, g.Expires, proof)
	if e != nil {
		return nil, e
	}
	out["source_token"] = token
	return out, nil
}

func drawerExcerpt(text string, limit int) string {
	r := []rune(text)
	return string(r[:min(limit, len(r))])
}
func sparseDrawerText(text string) bool {
	letters := 0
	for _, r := range text {
		if unicode.IsLetter(r) {
			letters++
		}
	}
	return letters < 12 || strings.EqualFold(strings.TrimSpace(text), "[image placeholder]")
}
func (s *Server) drawerOriginalImage(ctx context.Context, id, rel string) ([]byte, string, error) {
	f, err := s.Lib.Boards.StudySource(ctx, id, rel)
	if err != nil {
		return nil, "", err
	}
	defer f.Close()
	const limit = 8 << 20
	b, err := io.ReadAll(io.LimitReader(f, limit+1))
	if err != nil {
		return nil, "", err
	}
	mime := http.DetectContentType(b)
	if len(b) > limit || !slices.Contains([]string{"image/png", "image/jpeg", "image/webp"}, mime) {
		return nil, "", board.ErrStudyLimit
	}
	return b, mime, nil
}
func (s *Server) drawerMaterialPreview(_ http.ResponseWriter, r *http.Request) (any, error) {
	q := r.URL.Query()
	page, e := strconv.Atoi(q.Get("page"))
	if e != nil {
		return nil, badRequest("页码无效")
	}
	p, proof, e := s.drawerPage(r.Context(), r.PathValue("id"), q.Get("lecture_id"), q.Get("path"), page)
	if e != nil {
		return nil, studyError(e)
	}
	if q.Get("fingerprint") != proof.Version {
		return nil, apiError{412, "原件已更改，请重新阅读"}
	}
	return map[string]any{"data": p.PNG, "page": page, "count": p.Count}, nil
}
func (s *Server) drawerQuiz(ctx context.Context, w http.ResponseWriter, r *http.Request, canvas string, g deskGrant) (any, error) {
	var in struct {
		Title     string             `json:"title"`
		Questions []deskQuizQuestion `json:"questions"`
	}
	if e := deskBody(w, r, &in); e != nil {
		return nil, e
	}
	course, e := s.quizCourse(ctx, appGrant{Canvas: canvas}, "", "")
	if e != nil {
		return nil, e
	}
	quiz := store.Quiz{CanvasID: canvas, CourseID: course, Title: in.Title, Source: "agent"}
	for _, row := range in.Questions {
		proof, e := s.bridge.proofs.lookup(g.Session, g.Task, canvas, row.Token)
		if e != nil {
			return nil, e
		}
		if _, e = s.verifyDeskRead(ctx, proof); e != nil {
			return nil, e
		}
		question := row.QuizQuestion
		question.Ref = quizEvidenceLink(proof)
		quiz.Questions = append(quiz.Questions, question)
	}
	saved, created, e := s.Lib.Courses.SaveQuizOperation(ctx, digest([]byte("drawer-quiz/"+g.Task)), quiz)
	if e != nil {
		return nil, creationOperationError(e)
	}
	if created {
		s.quizzesChanged(saved.ID)
	}
	return map[string]any{"quiz_id": saved.ID, "title": saved.Title, "count": len(saved.Questions)}, nil
}

func (s *Server) drawerCourseResources(_ http.ResponseWriter, r *http.Request) (any, error) {
	rows, err := s.Lib.Boards.DrawerCourseResources(r.Context(), r.PathValue("id"), r.URL.Query().Get("q"))
	return rows, studyError(err)
}

func (s *Server) drawerPage(ctx context.Context, canvas, lecture, rel string, page int) (board.PDFPreview, evidenceRead, error) {
	if lecture == "" {
		return s.deskMaterialPage(ctx, canvas, rel, page)
	}
	var p board.PDFPreview
	var proof evidenceRead
	lec, e := s.St.Lecture(ctx, lecture)
	if e != nil {
		return p, proof, e
	}
	if e = s.checkCourse(ctx, canvas, lec.CourseID); e != nil {
		return p, proof, e
	}
	file, e := s.Lib.Boards.OpenDrawerCourseware(ctx, lecture, rel)
	if e != nil {
		return p, proof, e
	}
	defer file.Close()
	b, e := io.ReadAll(io.LimitReader(file, board.PDFPreviewLimit+1))
	if e != nil {
		return p, proof, e
	}
	if len(b) > board.PDFPreviewLimit {
		return p, proof, board.ErrStudyLimit
	}
	p, proof, e = s.readDeskPageBytes(ctx, canvas, rel, page, b)
	proof.Args.Lecture = lecture
	proof.Anchor.SourceLectureID = lecture
	return p, proof, e
}

func drawerTask(canvas, session, turn string) string {
	return digest([]byte(canvas + "|" + session + "|" + turn))[:32]
}
func drawerReceipt(d board.DeskDraft) map[string]any {
	added := 0
	card := ""
	for _, op := range d.Operations {
		if strings.HasPrefix(op.Op, "add") {
			added++
		}
		if card == "" && (strings.HasPrefix(op.Op, "add") || op.Op == "update") {
			card = op.ID
		}
	}
	return map[string]any{"task": d.ID, "state": d.Decision.State, "title": d.Title, "added": added, "card_id": card}
}
func (s *Server) undoDrawerQuiz(w http.ResponseWriter, r *http.Request) (any, error) {
	var q struct {
		Session string `json:"session_id"`
		Turn    string `json:"turn_id"`
		Quiz    string `json:"quiz_id"`
	}
	if err := deskBody(w, r, &q); err != nil {
		return nil, err
	}
	canvas := r.PathValue("id")
	sessions, err := s.Data.CanvasSessions(canvas)
	if err != nil {
		return nil, err
	}
	if !slices.Contains(sessions, q.Session) || !validSessionID(q.Turn) {
		return nil, apiError{403, "会话不属于此画布"}
	}
	op := digest([]byte("drawer-quiz/" + drawerTask(canvas, q.Session, q.Turn)))
	undone, err := s.Lib.Courses.UndoDeskQuiz(r.Context(), op, q.Quiz)
	if err != nil {
		return nil, studyError(err)
	}
	if undone {
		s.quizzesChanged(q.Quiz)
	}
	return map[string]bool{"undone": undone}, nil
}

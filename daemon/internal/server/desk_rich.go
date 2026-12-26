package server

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"io"
	"net/http"
	"os"
	"path"
	"reflect"
	"strings"
	"time"

	canvasdoc "github.com/walkerkiller/coursive/daemon/internal/canvas"
)

func (s *Server) canvasForDesk(kind, id string) string {
	if kind == "notebook" {
		return id
	}
	if kind != "lecture" || id == "" {
		return ""
	}
	b, _ := s.Lib.Native.Snapshot().Lecture(id)
	return b.ID
}
func (s *Server) courseTarget(id string) string {
	if id == "" {
		return ""
	}
	sp, _ := s.Lib.Native.Snapshot().Course(id)
	return sp.ID
}
func (s *evidenceStore) lookup(session, task, canvas, token string) (evidenceRead, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	p, ok := s.items[sha256.Sum256([]byte(token))]
	if !ok || token == "" || (p.Session != session || session == "" && p.Task != task) || p.Read.Canvas != canvas || !time.Now().Before(p.Until) {
		return evidenceRead{}, apiError{403, "请在当前画布会话重新读取来源并使用返回的 source_token"}
	}
	return p.Read, nil
}
func (s *Server) verifyDeskRead(ctx context.Context, p evidenceRead) (string, error) {
	changed := apiError{412, "证据原件或选区已变更，请重新读取并提交草稿"}
	if p.Tool == "read_course_source" {
		source, again, e := s.coursePassage(ctx, p.Canvas, p.Args)
		if e != nil || !reflect.DeepEqual(again, p) {
			return "", changed
		}
		return source.Text, nil
	}
	if p.Tool == "read_material_page" {
		page, again, err := s.drawerPage(ctx, p.Canvas, p.Args.Lecture, p.Args.Path, p.Args.Page)
		if err != nil {
			return "", err
		}
		if !reflect.DeepEqual(again, p) {
			return "", changed
		}
		return page.Text, nil
	}
	if p.Tool == "source_slice" {
		kind, id, e := s.Lib.Boards.ResolveCanvas(p.Canvas)
		if e != nil || p.Selection == nil {
			return "", changed
		}
		ctx, e = deskCtx(ctx, kind, id)
		if e != nil {
			return "", e
		}
		doc, e := s.Lib.Boards.StudyCanvas(ctx, id)
		if e != nil {
			return "", e
		}
		q := *p.Selection
		q.Revision = doc.Revision
		result, e := s.Lib.Boards.StudyContext(ctx, id, q)
		if e != nil {
			return "", e
		}
		for _, v := range result.Sources {
			if digest([]byte(v.Text)) == p.Version && reflect.DeepEqual(p.Anchor, v.Anchor) {
				if p.ImageHash != "" {
					raw, _, err := s.drawerOriginalImage(ctx, id, v.ImagePath)
					if err != nil || digest(raw) != p.ImageHash {
						return "", changed
					}
				}
				return v.Text, nil
			}
		}
		return "", changed
	}
	q := p.Args
	q.ExpectedVersion = p.Version
	again, body, e := s.readEvidence(ctx, p.Canvas, p.Tool, q)
	if e != nil {
		return "", e
	}
	if !reflect.DeepEqual(p.Anchor, again.Anchor) || p.Version != again.Version {
		return "", changed
	}
	return body, nil
}

func (s *Server) describeRichOperations(ctx context.Context, g deskGrant, ops []canvasdoc.DeskOperation) error {
	canvas := s.canvasForDesk(g.Kind, g.ID)
	for i := range ops {
		op := &ops[i]
		if len(op.SourceTokens) > 16 || (len(op.SourceTokens) > 0 && op.Op != "add" && op.Op != "add_widget_card" && op.Op != "update" && op.Op != "upsert_term_card") {
			return canvasdoc.ErrStudyInvalid
		}
		for _, token := range op.SourceTokens {
			task := g.EvidenceTask
			if task == "" {
				task = g.Task
			}
			proof, e := s.bridge.proofs.lookup(g.Session, task, canvas, token)
			if e != nil {
				return e
			}
			if _, e = s.verifyDeskRead(ctx, proof); e != nil {
				return e
			}
			b, e := json.Marshal(proof)
			if e != nil {
				return e
			}
			a := proof.Anchor
			// The durable pointer is workspace-local. Its receipt keeps the actual
			// original and course; opening the pointer verifies that original again.
			a.DocumentID = "desk-source/" + g.Task
			a.SourceLectureID = ""
			a.OriginalPath = ""
			op.Verified = append(op.Verified, canvasdoc.DeskSource{Anchor: a, Read: b})
		}
		op.SourceTokens = nil
		switch op.Op {
		case "add_quiz_card":
			q, e := s.scopedQuiz(ctx, canvas, op.QuizID)
			if e != nil {
				return e
			}
			if op.Title == "" {
				op.Title = q.Title
			}
			if op.Layout != nil {
				card := deskPracticeCard(q)
				op.Width, op.Height = card.W, card.H
			}
		case "add_lecture_card":
			lec, e := s.St.Lecture(ctx, op.LectureID)
			if e != nil {
				return apiError{404, "课次不存在"}
			}
			if e = s.checkCourse(ctx, canvas, lec.CourseID); e != nil {
				return e
			}
			if op.Title == "" {
				op.Title = lec.Title
			}
		case "add_material_card":
			if !nativeDeskMaterial(op.Path) {
				return canvasdoc.ErrStudyInvalid
			}
			f, e := s.Lib.Boards.OpenFolderMaterial(ctx, canvas, op.Path)
			if e != nil {
				return e
			}
			sum, e := deskMaterialHash(op.Path, f)
			f.Close()
			if e != nil {
				return e
			}
			op.MaterialSHA = sum
			if op.Title == "" {
				op.Title = path.Base(op.Path)
			}
		}
	}
	return nil
}
func nativeDeskMaterial(p string) bool {
	switch strings.ToLower(path.Ext(p)) {
	case ".svg", ".html", ".pdf", ".md", ".markdown", ".png", ".jpg", ".jpeg", ".webp", ".gif", ".mp4", ".mkv", ".webm", ".mov", ".m4v":
		return true
	}
	return false
}
func deskMaterialHash(name string, r io.Reader) (string, error) {
	switch strings.ToLower(path.Ext(name)) {
	case ".html", ".svg":
		limited := &io.LimitedReader{R: r, N: canvasdoc.StudyUploadLimit(name) + 1}
		sum, err := deskFileHash(limited)
		if limited.N == 0 {
			return "", canvasdoc.ErrStudyLimit
		}
		return sum, err
	}
	return deskFileHash(r)
}
func deskFileHash(r io.Reader) (string, error) {
	h := sha256.New()
	_, e := io.Copy(h, r)
	return hex.EncodeToString(h.Sum(nil)), e
}

// Conversion receives an immutable approved copy. An adjacent replacement
// cannot change the bytes delivered to the native PDF/image/video importer.
func (s *Server) snapshotDeskMaterial(ctx context.Context, kind, id string, op *canvasdoc.DeskOperation, files map[string]*os.File) error {
	canvas := s.canvasForDesk(kind, id)
	f, e := s.Lib.Boards.OpenFolderMaterial(ctx, canvas, op.Path)
	if e != nil {
		return e
	}
	defer f.Close()
	temp, e := os.CreateTemp("", "coursive-reviewed-material-")
	if e != nil {
		return e
	}
	files[op.ID] = temp
	h := sha256.New()
	limit := canvasdoc.StudyUploadLimit(op.Path)
	n, e := io.Copy(io.MultiWriter(temp, h), io.LimitReader(f, limit+1))
	if e != nil {
		return e
	}
	if n > limit {
		return canvasdoc.ErrStudyLimit
	}
	if hex.EncodeToString(h.Sum(nil)) != op.MaterialSHA {
		return apiError{412, "资料已变更，请重新提交资料卡"}
	}
	if _, e = temp.Seek(0, 0); e != nil {
		return e
	}

	return nil
}
func (s *Server) prepareDeskAcceptance(ctx context.Context, kind, id string, d *canvasdoc.DeskDraft, files map[string]*os.File) error {
	for i := range d.Operations {
		op := &d.Operations[i]
		for _, proof := range op.Verified {
			var p evidenceRead
			if json.Unmarshal(proof.Read, &p) != nil || p.Canvas != s.canvasForDesk(kind, id) {
				return canvasdoc.ErrStudyInvalid
			}
			if _, e := s.verifyDeskRead(ctx, p); e != nil {
				return e
			}
		}
		switch op.Op {
		case "add_material_card":
			if e := s.snapshotDeskMaterial(ctx, kind, id, op, files); e != nil {
				return e
			}
		case "add_quiz_card":
			q, e := s.scopedQuiz(ctx, s.canvasForDesk(kind, id), op.QuizID)
			if e != nil {
				return e
			}
			c := deskPracticeCard(q)
			c.Title = op.Title
			op.Materialized = &c
		case "add_lecture_card":
			lec, e := s.St.Lecture(ctx, op.LectureID)
			if e != nil {
				return e
			}
			if e = s.checkCourse(ctx, s.canvasForDesk(kind, id), lec.CourseID); e != nil {
				return e
			}
			op.Materialized = &canvasdoc.StudyObject{Type: "video", Generation: "desk-lecture", DocumentID: lec.ID, W: 640, H: 400, Title: op.Title}
		}
	}
	return nil
}
func (s *Server) deskSourceLocation(_ http.ResponseWriter, r *http.Request) (any, error) {
	kind, id := r.PathValue("kind"), r.PathValue("id")
	ctx, e := deskCtx(r.Context(), kind, id)
	if e != nil {
		return nil, e
	}
	drafts, e := s.Lib.Boards.DeskDrafts(ctx, id)
	if e != nil {
		return nil, e
	}
	for _, d := range drafts {
		if d.ID == r.PathValue("task") {
			for _, op := range d.Operations {
				for _, proof := range op.Verified {
					if proof.Anchor.ID != r.PathValue("anchor") {
						continue
					}
					var p evidenceRead
					if json.Unmarshal(proof.Read, &p) != nil || p.Canvas != s.canvasForDesk(kind, id) {
						return nil, canvasdoc.ErrStudyInvalid
					}
					body, e := s.verifyDeskRead(ctx, p)
					if e != nil {
						return nil, studyError(e)
					}
					return map[string]any{"text": body, "anchor": p.Anchor, "kind": p.Tool, "path": p.Args.Path, "lecture_id": p.Args.Lecture}, nil
				}
			}
		}
	}
	return nil, apiError{404, "未找到此来源，请重新读取"}
}

func (s *Server) previewDeskMaterial(w http.ResponseWriter, r *http.Request) (any, error) {
	kind, id := r.PathValue("kind"), r.PathValue("id")
	ctx, e := deskCtx(r.Context(), kind, id)
	if e != nil {
		return nil, e
	}
	drafts, e := s.Lib.Boards.DeskDrafts(ctx, id)
	if e != nil {
		return nil, e
	}
	for _, d := range drafts {
		if d.ID != r.PathValue("task") {
			continue
		}
		for _, op := range d.Operations {
			if op.ID != r.PathValue("card") || op.Op != "add_material_card" {
				continue
			}
			f, e := s.Lib.Boards.OpenFolderMaterial(ctx, s.canvasForDesk(kind, id), op.Path)
			if e != nil {
				return nil, materialError(e)
			}
			defer f.Close()
			sum, e := deskMaterialHash(op.Path, f)
			if e != nil {
				return nil, e
			}
			if sum != op.MaterialSHA {
				return nil, apiError{412, "资料已变更，请重新提交资料卡"}
			}
			if _, e = f.Seek(0, 0); e != nil {
				return nil, e
			}
			switch strings.ToLower(path.Ext(op.Path)) {
			case ".pdf":
				v, e := s.Lib.Boards.PreviewPDF(ctx, f, 1)
				return v, studyError(e)
			case ".svg", ".html":
				limit := canvasdoc.StudyUploadLimit(op.Path)
				b, e := io.ReadAll(io.LimitReader(f, limit+1))
				if int64(len(b)) > limit {
					return nil, studyError(canvasdoc.ErrStudyLimit)
				}
				return map[string]any{"text": string(b)}, e
			case ".md", ".markdown":
				b, e := io.ReadAll(io.LimitReader(f, 64001))
				if len(b) > 64000 {
					b = b[:64000]
				}
				return map[string]any{"text": string(b)}, e
			default:
				s.serveMaterialFile(w, r, f, path.Base(op.Path))
				return nil, nil
			}
		}
	}
	return nil, apiError{404, "资料卡不存在"}
}

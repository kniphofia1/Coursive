package server

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/url"
	"os"
	"reflect"
	"regexp"
	"slices"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/agent"
	board "github.com/walkerkiller/coursive/daemon/internal/canvas"
)

type deskMemoryInput struct {
	Course      string `json:"course_id,omitempty"`
	Card        string `json:"card_id,omitempty"`
	Observation string `json:"observation,omitempty"`
	Request     string `json:"request_id,omitempty"`
	board.CardMemoryPatch
}
type deskMemorySnapshot struct {
	Card                  string
	BeforeCard, AfterCard board.CardMemory
	Path                  string
	Before                *string
	AfterHash             string
}

var memorySlug = regexp.MustCompile(`^[a-z0-9][a-z0-9_-]{0,63}$`)

func courseMemoryFile(course string) string {
	if !memorySlug.MatchString(course) || strings.HasPrefix(course, "id-hash-") {
		course = "id-hash-" + digest([]byte(course))[:48]
	}
	return "courses/" + course + ".md"
}
func canvasMemoryFile(canvas string) string { return "canvases/" + digest([]byte(canvas)) + ".md" }
func (s *Server) memoryRead(ctx context.Context, path string) (*string, error) {
	var out struct {
		Content string `json:"content"`
	}
	e := s.Agent.Call(ctx, "GET", "/bot/memory/file?path="+url.QueryEscape(path), nil, &out)
	var h *agent.HostError
	if errors.As(e, &h) && h.Status == 404 {
		return nil, nil
	}
	if e != nil {
		return nil, apiError{503, "学习记忆服务不可用"}
	}
	if len(out.Content) > 16<<10 {
		return nil, board.ErrStudyLimit
	}
	return &out.Content, nil
}
func (s *Server) memoryCAS(ctx context.Context, path string, hash, content *string) error {
	e := s.Agent.Call(ctx, "POST", "/bot/memory/desk-compare", map[string]any{"path": path, "expected": hash, "content": content}, nil)
	var h *agent.HostError
	if errors.As(e, &h) {
		if h.Status == 409 {
			return board.ErrStudyConflict
		}
		return badRequest("学习记忆写入被拒绝")
	}
	if e != nil {
		return apiError{503, "学习记忆服务不可用"}
	}
	return nil
}
func (s *Server) memoryTool(w http.ResponseWriter, r *http.Request, g appGrant, name string) (any, error) {
	var q deskMemoryInput
	if e := deskBody(w, r, &q); e != nil {
		return nil, e
	}
	if q.Course != "" {
		if e := s.checkCourse(r.Context(), g.Canvas, q.Course); e != nil {
			return nil, e
		}
	}
	if q.Card != "" {
		d, e := s.documentFor(r.Context(), g.Canvas)
		if e != nil {
			return nil, e
		}
		if !slices.ContainsFunc(d.Objects, func(c board.StudyObject) bool { return c.ID == q.Card }) {
			return nil, apiError{404, "卡片不存在"}
		}
	}
	patch := q.Summary != nil || q.Mastery != nil || q.OpenQuestions != nil
	if name == "read_learning_memory" {
		if patch || q.Observation != "" || q.Request != "" {
			return nil, board.ErrStudyInvalid
		}
		files := []string{"preferences.md"}
		_, spaceScope := s.Lib.Boards.SpaceCourse(g.Canvas)
		if spaceScope {
			files = append(files, courseMemoryFile(q.Course))
		} else {
			c, e := s.Lib.Boards.CanvasSummaryOf(r.Context(), g.Canvas)
			if e != nil {
				return nil, e
			}
			files = append(files, canvasMemoryFile(g.Canvas))
			for _, id := range c.PackIDs {
				if q.Course == "" || q.Course == id {
					files = append(files, courseMemoryFile(id))
				}
			}
		}
		contents := map[string]string{}
		for _, f := range files {
			v, e := s.memoryRead(r.Context(), f)
			if e != nil {
				return nil, e
			}
			if v != nil {
				contents[f] = *v
			}
		}
		cards := map[string]board.CardMemory{}
		if !spaceScope {
			m, e := s.Lib.Boards.CanvasMemory(r.Context(), g.Canvas)
			if e != nil {
				return nil, e
			}
			cards = m.Cards
		}
		if q.Card != "" {
			cards = map[string]board.CardMemory{q.Card: cards[q.Card]}
		}
		return map[string]any{"cards": cards, "files": contents, "is_evidence": false, "provenance": "learning_memory"}, nil
	}
	if (!patch && strings.TrimSpace(q.Observation) == "") || patch && q.Card == "" || len(q.Observation) > 16000 {
		return nil, board.ErrStudyInvalid
	}
	texts := []string{q.Observation}
	if q.Summary != nil {
		texts = append(texts, *q.Summary)
	}
	if q.Mastery != nil {
		texts = append(texts, *q.Mastery)
	}
	if q.OpenQuestions != nil {
		texts = append(texts, *q.OpenQuestions...)
	}
	for _, v := range texts {
		if sensitiveMemory(v) {
			return nil, badRequest("学习记忆中含有隐私信息，写入已拒绝")
		}
	}
	nonce := q.Request
	q.Request = ""
	return s.queueLocalWrite(r.Context(), g, name, nonce, q)
}

var observationBreaks = regexp.MustCompile("\r\n|[\n\r\v\f\u0085\u2028\u2029]")

func appendDeskObservation(previous, observation string) string {
	if previous != "" && !strings.HasSuffix(previous, "\n") {
		previous += "\n"
	}
	const marker = "[外部助手] "
	return previous + marker + observationBreaks.ReplaceAllString(strings.TrimSpace(observation), "\n"+marker) + "\n"
}

func (s *Server) applyDeskMemory(ctx context.Context, a *appAction) error {
	var q deskMemoryInput
	if e := json.Unmarshal(a.Input, &q); e != nil {
		return e
	}
	rec, e := s.readReceipt(a.Journal)
	if e != nil {
		return e
	}
	if q.Course != "" {
		if e = s.checkCourse(ctx, a.Target, q.Course); e != nil {
			return e
		}
	}
	snap := rec.Memory
	if snap == nil {
		snap = &deskMemorySnapshot{}
		rec.Memory = snap
	}
	if q.Observation != "" {
		f := canvasMemoryFile(a.Target)
		if q.Course != "" {
			f = courseMemoryFile(q.Course)
		}
		current, e := s.memoryRead(ctx, f)
		if e != nil {
			return e
		}
		old := ""
		var expected *string
		if current != nil {
			old = *current
			h := digest([]byte(old))
			expected = &h
		}
		if expected == nil || *expected != snap.AfterHash {
			if snap.Path != "" && !reflect.DeepEqual(current, snap.Before) {
				return board.ErrStudyConflict
			}
			body := appendDeskObservation(old, q.Observation)
			if len(body) > 16<<10 {
				return board.ErrStudyLimit
			}
			snap.Path, snap.Before, snap.AfterHash = f, current, digest([]byte(body))
			if e = s.saveReceipt(rec); e != nil {
				return e
			}
			if e = s.memoryCAS(ctx, f, expected, &body); e != nil {
				return e
			}
		}
	}
	if q.Card != "" && (q.Summary != nil || q.Mastery != nil || q.OpenQuestions != nil) {
		_, e = s.Lib.Boards.PatchDeskCardMemory(ctx, a.Target, q.Card, q.CardMemoryPatch, nil, func(before, after board.CardMemory) error {
			if snap.Card != "" {
				if reflect.DeepEqual(before, snap.AfterCard) {
					return errMemoryApplied
				}
				if !reflect.DeepEqual(before, snap.BeforeCard) {
					return board.ErrStudyConflict
				}
			}
			snap.Card, snap.BeforeCard, snap.AfterCard = q.Card, before, after
			return s.saveReceipt(rec)
		})
		if e != nil && !errors.Is(e, errMemoryApplied) {
			if snap.Path != "" {
				if restore := s.memoryCAS(ctx, snap.Path, &snap.AfterHash, snap.Before); restore != nil {
					return errors.Join(e, restore)
				}
			}
			return e
		}
	}
	a.Receipt = map[string]any{"canvas_id": a.Target, "card_id": q.Card, "is_evidence": false}
	return nil
}

var errMemoryApplied = errors.New("记忆已写入")

func (s *Server) undoDeskMemory(ctx context.Context, r deskReceipt) ([]string, error) {
	m := r.Memory
	if m == nil {
		return nil, board.ErrStudyConflict
	}
	kept := []string{}
	if m.Card != "" {
		_, e := s.Lib.Boards.PatchDeskCardMemory(ctx, r.Canvas, m.Card, board.CardMemoryPatch{}, &m.BeforeCard, func(cur, _ board.CardMemory) error {
			if reflect.DeepEqual(cur, m.BeforeCard) {
				return errMemoryApplied
			}
			if !reflect.DeepEqual(cur, m.AfterCard) {
				return board.ErrStudyConflict
			}
			return nil
		})
		if errors.Is(e, board.ErrStudyConflict) || errors.Is(e, os.ErrNotExist) {
			kept = append(kept, m.Card)
		} else if e != nil && !errors.Is(e, errMemoryApplied) {
			return kept, e
		}
	}
	if m.Path != "" {
		cur, e := s.memoryRead(ctx, m.Path)
		if e != nil {
			return kept, e
		}
		if !reflect.DeepEqual(cur, m.Before) {
			e = s.memoryCAS(ctx, m.Path, &m.AfterHash, m.Before)
			if errors.Is(e, board.ErrStudyConflict) {
				kept = append(kept, m.Path)
			} else if e != nil {
				return kept, e
			}
		}
	}
	return kept, nil
}

package lms

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"maps"
	"sort"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/sources"
)

type AssignmentChange struct {
	Action string `json:"action"`
	ID     string `json:"id"`
	Title  string `json:"title"`
	Before string `json:"previous,omitempty"`
	Due    string `json:"due,omitempty"`
	Note   string `json:"note,omitempty"`
}
type AssignmentReview struct {
	Changes []AssignmentChange `json:"changes"`
	Token   string             `json:"token"`
}

func (s *Service) SetNote(id, note string) error {
	return s.SetNoteIfCurrent(id, note, nil)
}
func (s *Service) SetNoteIfCurrent(id, note string, base *string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if e := s.loadLocked(); e != nil {
		return e
	}
	_, ps, _, _, found := s.findLocked(id)
	if !found {
		return ErrNotFound
	}
	if base != nil && (ps.Hidden[id] || ps.Notes[id] != *base) {
		return ErrAssignmentChanged
	}
	return saveOverrideLocked(s, &ps.Notes, id, note, strings.TrimSpace(note) != "")
}
func deadline(a sources.Assignment) string {
	if a.DueAt == nil {
		return ""
	}
	return a.DueAt.Local().Format("2006-01-02 15:04")
}

// Merge a complete assignment snapshot. A missing course result is a
// failed read. Only a successful empty result can cancel its assignments.
func reviewSource(source string, ps *platformState, courses []sources.LMSCourse, rows map[string][]sources.Assignment) ([]AssignmentChange, []sources.LMSCourse) {
	var changes []AssignmentChange
	seen := map[string]bool{}
	for _, co := range courses {
		seen[co.ID] = true
		incoming, ok := rows[co.ID]
		if !ok {
			rows[co.ID] = ps.Assignments[co.ID]
			continue
		}
		old := map[string]sources.Assignment{}
		for _, a := range ps.Assignments[co.ID] {
			old[a.ID] = a
		}
		for _, a := range incoming {
			before, exists := old[a.ID]
			delete(old, a.ID)
			if a.DueAt == nil && before.DueAt == nil {
				continue
			}
			id := itemID(source, a.ID)
			op := "skip"
			switch {
			case !exists || before.DueAt == nil:
				op = "add"
			case a.DueAt == nil:
				op = "cancel"
			case deadline(a) != deadline(before) || a.Title != before.Title || a.Submitted != before.Submitted:
				op = "update"
			}
			if op == "cancel" && ps.Notes[id] != "" {
				op = "conflict"
				for i := range incoming {
					if incoming[i].ID == a.ID {
						incoming[i] = before
					}
				}
			}
			changes = append(changes, AssignmentChange{op, id, a.Title, deadline(before), deadline(a), ps.Notes[id]})
		}
		for _, a := range old {
			if a.DueAt == nil {
				continue
			}
			id := itemID(source, a.ID)
			op := "cancel"
			if ps.Notes[id] != "" {
				op = "conflict"
				rows[co.ID] = append(rows[co.ID], a)
			}
			changes = append(changes, AssignmentChange{op, id, a.Title, deadline(a), "", ps.Notes[id]})
		}
	}
	for _, co := range ps.Courses {
		if seen[co.ID] {
			continue
		}
		for _, a := range ps.Assignments[co.ID] {
			if a.DueAt == nil {
				continue
			}
			id := itemID(source, a.ID)
			op := "cancel"
			if ps.Notes[id] != "" {
				op = "conflict"
				rows[co.ID] = append(rows[co.ID], a)
				if !seen[co.ID] {
					courses = append(courses, co)
					seen[co.ID] = true
				}
			}
			changes = append(changes, AssignmentChange{op, id, a.Title, deadline(a), "", ps.Notes[id]})
		}
	}
	return changes, courses
}

// ReviewAssignments performs no writes on preview. Re-read on confirmation
// and compare both the source delta and local annotations before publication.
func (s *Service) ReviewAssignments(ctx context.Context, expected string) (AssignmentReview, error) {
	out := AssignmentReview{Changes: []AssignmentChange{}}
	if s.Sources == nil {
		return out, ErrNoSource
	}
	s.mu.Lock()
	before := s.forgetCount
	s.mu.Unlock()
	sourcesNow := s.Sources()
	if len(sourcesNow) == 0 {
		return out, ErrNoSource
	}
	snapshots := map[string]*platformState{}
	for _, src := range sourcesNow {
		courses, e := src.Platform.LMSCourses(ctx)
		if e != nil {
			return out, e
		}
		fresh := &platformState{Title: src.Title, Courses: courses, Assignments: map[string][]sources.Assignment{}}
		ids := map[string]bool{}
		for _, co := range courses {
			rows, e := src.Platform.Assignments(ctx, co.ID)
			if e != nil {
				return out, e
			}
			for _, a := range rows {
				if a.ID == "" || ids[a.ID] {
					return out, ErrAssignmentChanged
				}
				ids[a.ID] = true
			}
			fresh.Assignments[co.ID] = append([]sources.Assignment(nil), rows...)
		}
		snapshots[src.ID] = fresh
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if e := s.loadLocked(); e != nil {
		return out, e
	}
	if before != s.forgetCount || len(s.syncing) > 0 {
		return out, ErrAssignmentChanged
	}
	input, _ := json.Marshal(snapshots)
	result := func(state map[string]*platformState) string {
		// The HTTP handler auto-links courses immediately after applying.
		// Only assignment data and local overrides belong to the receipt.
		reviewed := map[string]platformState{}
		for id := range snapshots {
			if ps := state[id]; ps != nil {
				reviewed[id] = platformState{Courses: ps.Courses, Assignments: ps.Assignments, Notes: ps.Notes, Done: ps.Done, Hidden: ps.Hidden}
			}
		}
		b, _ := json.Marshal([]any{json.RawMessage(input), reviewed})
		return fmt.Sprintf("%x", sha256.Sum256(b))
	}
	if expected != "" && s.st.LastReview == expected && s.st.ReviewResult == result(s.st.Sources) {
		out.Token = expected
		return out, nil
	}
	next := maps.Clone(s.st.Sources)
	for id, fresh := range snapshots {
		current := next[id]
		if current == nil {
			current = &platformState{}
		}
		diff, cs := reviewSource(id, current, append([]sources.LMSCourse(nil), fresh.Courses...), fresh.Assignments)
		out.Changes = append(out.Changes, diff...)
		copy := *current
		copy.Courses, copy.Assignments, copy.Title = cs, fresh.Assignments, fresh.Title
		copy.SyncedAt = time.Now().UnixMilli()
		next[id] = &copy
	}
	sort.Slice(out.Changes, func(i, j int) bool { return out.Changes[i].ID < out.Changes[j].ID })
	b, _ := json.Marshal([]any{out.Changes, snapshots})
	out.Token = fmt.Sprintf("%x", sha256.Sum256(b))
	if expected == "" {
		return out, nil
	}
	if out.Token != expected {
		return out, ErrAssignmentChanged
	}
	if e := ctx.Err(); e != nil {
		return out, e
	}
	previous := s.st
	s.st.LastReview = expected
	s.st.ReviewResult = result(next)
	s.st.Sources = next
	if e := s.saveLocked(); e != nil {
		s.st = previous
		return out, e
	}
	return out, nil
}

package canvas

import (
	"context"
	"encoding/json"
	"fmt"
	"net/url"
	"os"
	"path"
	"regexp"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

// Conversation history is independent of layout undo; deleting a card retains its recoverable sidecar.
type StudyFocusChip struct {
	ID           string       `json:"id"`
	Kind         string       `json:"kind"`
	Label        string       `json:"label"`
	ObjectID     string       `json:"object_id,omitempty"`
	Path         string       `json:"path,omitempty"`
	Quote        string       `json:"quote,omitempty"`
	Anchor       *StudyAnchor `json:"anchor,omitempty"`
	AttachmentID string       `json:"attachment_id,omitempty"`
}

func ValidTurnFocus(chips []StudyFocusChip) bool {
	if len(chips) > 16 {
		return false
	}
	ids := map[string]bool{}
	for _, chip := range chips {
		if !ValidStudyID(chip.ID) || ids[chip.ID] || len(chip.Label) > 960 || len(chip.Quote) > 16000 {
			return false
		}
		ids[chip.ID] = true
		if chip.Anchor != nil && !ValidStudyAnchor(*chip.Anchor) {
			return false
		}
		switch chip.Kind {
		case "card", "passage":
			if !ValidStudyID(chip.ObjectID) {
				return false
			}
		case "courseware":
			if !ValidMaterialPath(chip.Path, false) || !ValidStudyID(chip.ObjectID) {
				return false
			}
		case "lesson":
			if !ValidStudyID(chip.ObjectID) {
				return false
			}
		case "file":
			if !ValidMaterialPath(chip.Path, false) {
				return false
			}
		case "region":
			if chip.AttachmentID != "" && !ValidStudyID(chip.AttachmentID) {
				return false
			}
		default:
			return false
		}
	}
	return true
}

type StudyTurn struct {
	TopicID      string            `json:"topicId,omitempty"`
	Digest       bool              `json:"digest,omitempty"`
	RefFiles     []AttachmentRef   `json:"files,omitempty"`
	ParentID     string            `json:"parentId,omitempty"`
	AmbientFocus *StudyFocusChip   `json:"ambient_focus,omitempty"`
	Chips        []StudyFocusChip  `json:"chips,omitempty"`
	Attachments  []StudyAttachment `json:"attachments,omitempty"`
	ContextScope string            `json:"context_scope,omitempty"`
	ID           string            `json:"id"`
	Question     string            `json:"question"`
	Answer       string            `json:"answer"`
	Thinking     string            `json:"thinking,omitempty"`
	ThinkingMs   int               `json:"thinking_ms,omitempty"`
	ContextKey   string            `json:"context_key"`
	State        string            `json:"state"`
	Error        string            `json:"error,omitempty"`
	Result       json.RawMessage   `json:"result,omitempty"`
}

// StudyEvidence is one citation the assistant host issued for a passage,
// transcript line or inspected region it read in a run (spec 0027).
type StudyEvidence struct {
	ID       string      `json:"id"`
	SourceID string      `json:"source_id"`
	Kind     string      `json:"kind"`
	Status   string      `json:"status"`
	Label    string      `json:"label,omitempty"`
	Anchor   StudyAnchor `json:"anchor"`
	// CourseSource identifies a passage read through course scope (spec 0029);
	// the app re-reads and revalidates it on click instead of storing its text.
	TeachingRef  string             `json:"teaching_ref,omitempty"`
	CourseSource *StudyCourseSource `json:"course_source,omitempty"`
}

// StudySuggestion is a next step the learner may choose; it runs nothing.
type StudySuggestion struct {
	Kind       string `json:"kind"`
	EvidenceID string `json:"evidence_id,omitempty"`
	Text       string `json:"text,omitempty"`
}

// StudyTurnResult is the part of a turn result the daemon understands.
// Older turns carry only sources and keep loading unchanged.
type StudyTurnResult struct {
	Archived      bool              `json:"archived,omitempty"`
	SchemaVersion int               `json:"schema_version,omitempty"`
	Evidence      []StudyEvidence   `json:"evidence,omitempty"`
	Suggestions   []StudySuggestion `json:"suggestions,omitempty"`
}

func ValidStudyTurnResult(raw json.RawMessage) bool {
	if len(raw) == 0 || string(raw) == "null" {
		return true
	}
	var r StudyTurnResult
	if json.Unmarshal(raw, &r) != nil || r.SchemaVersion < 0 || r.SchemaVersion > 2 || len(r.Suggestions) > 2 {
		return false
	}
	if len(r.Evidence) > 120 || len(r.Evidence) > 24 && !r.Archived {
		return false
	}
	issued := map[string]bool{}
	for _, e := range r.Evidence {
		if !studyEvidenceID.MatchString(e.ID) || issued[e.ID] || len(e.SourceID) > 120 || len(e.Label) > 400 || !ValidStudyAnchor(e.Anchor) ||
			(e.CourseSource != nil && (e.CourseSource.Text != "" || !validStudyCourseSource(*e.CourseSource))) {
			return false
		}
		if e.TeachingRef != "" {
			u, err := url.Parse(e.TeachingRef)
			if err != nil || len(e.TeachingRef) > 8192 || u.Scheme != "coursive" || u.User != nil || u.Query().Get("v") != "1" {
				return false
			}
			ids := strings.Split(strings.TrimPrefix(u.Path, "/"), "/")
			if ids[0] != e.Anchor.SourceLectureID || !ValidStudyID(ids[0]) {
				return false
			}
			switch u.Host {
			case "lecture", "courseware":
				if len(ids) != 1 {
					return false
				}
			case "slide":
				if len(ids) != 2 {
					return false
				}
			default:
				return false
			}
		}
		issued[e.ID] = true
		switch e.Kind {
		case "exact_text", "timestamped_transcript", "visual_observation":
		default:
			return false
		}
		switch e.Status {
		case "verified", "stale", "unavailable":
		default:
			return false
		}
	}
	for _, s := range r.Suggestions {
		switch {
		case s.Kind == "open_source" && issued[s.EvidenceID] && s.Text == "":
		case s.Kind == "ask_followup" && s.EvidenceID == "" && s.Text != "" && len(s.Text) <= 600:
		default:
			return false
		}
	}
	return true
}

var (
	studyEvidenceID = regexp.MustCompile(`^e[0-9]{1,3}$`)
)

type StudyConversation struct {
	TurnOrder        []string            `json:"turnOrder,omitempty"`
	ActiveLeafID     string              `json:"activeLeafId,omitempty"`
	Inactive         []StudyTurn         `json:"inactiveTurns,omitempty"`
	ContextScope     string              `json:"context_scope,omitempty"`
	DraftAttachments []StudyAttachment   `json:"draft_attachments,omitempty"`
	Version          int                 `json:"version"`
	Revision         int64               `json:"revision"`
	ID               string              `json:"id"`
	Draft            string              `json:"draft"`
	Query            StudyContextRequest `json:"query"`
	AllowImages      bool                `json:"allow_images"`
	Turns            []StudyTurn         `json:"turns"`
}

func ReadStudyConversation(root *os.Root, name, id string) (StudyConversation, error) {
	out := StudyConversation{Version: 1, ID: id, Turns: []StudyTurn{}}
	b, e := root.ReadFile(name)
	if os.IsNotExist(e) {
		return out, nil
	}
	if e != nil {
		return out, e
	}
	if len(b) > 4<<20 {
		return out, ErrStudyLimit
	}
	e = json.Unmarshal(b, &out)
	if out.ContextScope == "" {
		out.ContextScope = "selected"
	}
	return out, e
}

func (l *Service) StudyConversation(ctx context.Context, lecture, id string, next *StudyConversation) (StudyConversation, error) {
	if !ValidStudyID(id) {
		return StudyConversation{}, ErrStudyInvalid
	}
	defer l.Entities.Acquire(l.boardKey(lecture))()
	root, dir, e := l.StudyRoot(ctx, lecture)
	if e != nil {
		return StudyConversation{}, e
	}
	defer root.Close()
	var board spaces.Canvas
	if e = spaces.Read(root, dir+"/canvas.json", &board); e != nil {
		return StudyConversation{}, e
	}
	conv, location, e := l.Native.Snapshot().Conversation(board.ID, id)
	if e != nil {
		return StudyConversation{}, e
	}
	name := location + "/tree.json"
	old, e := ReadStudyConversation(root, name, id)
	if e != nil || next == nil {
		return old, e
	}
	if next.ID != id || (next.Version != 1 && next.Version != 2) || next.Version < old.Version || next.Revision < 0 || len(next.Draft) > 16000 || len(next.TurnOrder) > 300 || len(next.Turns)+len(next.Inactive) > 300 || len(next.Query.Objects) > MaxStudyObjects {
		return old, ErrStudyInvalid
	}
	if next.Revision != old.Revision {
		return old, ErrStudyConflict
	}
	if next.ContextScope == "" {
		next.ContextScope = "selected"
	}
	if IsStandalone(ctx, lecture) && next.ContextScope != "selected" {
		return old, ErrStudyInvalid
	}
	if next.ContextScope != "selected" && next.ContextScope != "course" {
		return old, ErrStudyInvalid
	}
	if next.Version == 1 && (next.ContextScope != "selected" || len(next.DraftAttachments) > 0) {
		return old, ErrStudyInvalid
	}
	if e = ValidateStudyAttachments(root, dir, next.DraftAttachments); e != nil {
		return old, e
	}
	seen := map[string]bool{}
	for _, t := range append(append([]StudyTurn{}, next.Turns...), next.Inactive...) {
		if a := t.AmbientFocus; a != nil && ((a.Kind != "card" && a.Kind != "passage") || !ValidTurnFocus([]StudyFocusChip{*a})) {
			return old, ErrStudyInvalid
		}
		if (t.TopicID != "" && !ValidStudyID(t.TopicID)) || !ValidTurnFocus(t.Chips) || !ValidStudyID(t.ID) || seen[t.ID] || len(t.Question) > 16000 || len(t.Answer) > 48000 || len(t.Thinking) > 48000 || t.ThinkingMs < 0 || len(t.ContextKey) > 128 || len(t.Error) > 4000 || len(t.Result) > 400000 || !ValidStudyTurnResult(t.Result) {
			return old, ErrStudyInvalid
		}
		if t.ContextScope != "" && t.ContextScope != "selected" && t.ContextScope != "course" {
			return old, ErrStudyInvalid
		}
		if next.Version == 1 && (len(t.Attachments) > 0 || t.ContextScope == "course") {
			return old, ErrStudyInvalid
		}
		if len(t.RefFiles) > 12 {
			return old, ErrStudyInvalid
		}
		for _, ref := range t.RefFiles {
			canvas := board.ID
			if ref.Owner != canvas || ref.Source != "canvas" || ref.MaterialID != "" || !attachmentHash.MatchString(ref.Hash) || !ValidMaterialPath(ref.Name, false) || path.Base(ref.Name) != ref.Name || ref.Size < 1 || ref.Size > StudyAssetLimit {
				return old, ErrStudyInvalid
			}
		}
		if e = ValidateStudyAttachments(root, dir, t.Attachments); e != nil {
			return old, e
		}
		if e = ValidateStudyCitations(t.Result); e != nil {
			return old, e
		}
		seen[t.ID] = true
		switch t.State {
		case "preparing", "running", "done", "error", "cancelled", "interrupted", "pending", "applied":
		default:
			return old, ErrStudyInvalid
		}
	}
	if next.ActiveLeafID != "" && (len(next.Turns) == 0 || next.Turns[len(next.Turns)-1].ID != next.ActiveLeafID) {
		return old, ErrStudyInvalid
	}
	for i, turn := range next.Turns {
		if turn.ParentID != "" && (i == 0 || next.Turns[i-1].ID != turn.ParentID) {
			return old, ErrStudyInvalid
		}
	}
	for _, turn := range next.Inactive {
		if turn.ParentID != "" && !seen[turn.ParentID] {
			return old, ErrStudyInvalid
		}
	}
	if old.Version == 1 && next.Version == 2 {
		if original, err := root.ReadFile(name); err == nil {
			backup := location + "/tree.pre-v2.json"
			if _, err = root.Lstat(backup); os.IsNotExist(err) {
				if e = filecommit.PrivateBytes(root, backup, original); e != nil {
					return old, e
				}
			} else if err != nil {
				return old, err
			}
		} else if !os.IsNotExist(err) {
			return old, err
		}
	}
	next.Revision++
	b, e := json.Marshal(next)
	if e != nil {
		return old, e
	}
	if len(b) > 4<<20 {
		return old, ErrStudyLimit
	}
	if e = l.Native.WriteTree(root, conv, b); e != nil {
		return old, e
	}
	return *next, nil
}

// Course material selection must resolve an indexed file in the workspace's own course.
// Original bytes are never changed. External imports still use the existing managed asset boundary.
func (l *Service) ImportStudyMaterial(ctx context.Context, lecture, rel string) (StudyImport, error) {
	var out StudyImport
	lec, e := l.Store.Lecture(ctx, lecture)
	if e != nil {
		return out, e
	}
	items, e := l.CourseCatalog(ctx, lec.CourseID)
	if e != nil {
		return out, e
	}
	var item *CatalogItem
	rel = l.courses.CurrentCoursewarePath(ctx, rel)
	for i := range items {
		if items[i].Path == rel {
			item = &items[i]
			break
		}
	}
	if item == nil {
		return out, fmt.Errorf("%w：资料不属于当前课程", ErrStudyInvalid)
	}
	root, e := os.OpenRoot(l.Root)
	if e != nil {
		return out, e
	}
	defer root.Close()
	if path.Clean(rel) != rel || strings.Contains(rel, "\\") || CheckedStudyDir(root, path.Dir(rel), false) != nil {
		return out, ErrStudyInvalid
	}
	st, e := root.Lstat(rel)
	if e != nil || !st.Mode().IsRegular() {
		return out, ErrStudyInvalid
	}
	if item.FileType == "mp4" || item.FileType == "mov" || item.FileType == "mkv" || item.FileType == "webm" {
		return StudyImport{Objects: []StudyObject{{ID: StudyID(), Type: "video", Layer: "main", W: 640, H: 440, Title: item.Name, OriginalPath: item.Path, SourceLectureID: item.LectureID}}}, nil
	}
	f, e := root.Open(rel)
	if e != nil {
		return out, e
	}
	defer f.Close()
	out, e = l.ImportStudyModule(ctx, lecture, path.Base(item.Path), f)
	if e == nil {
		for i := range out.Objects {
			out.Objects[i].SourceLectureID = item.LectureID
			out.Objects[i].OriginalPath = item.Path
		}
	}
	return out, e
}

// Material references stay confined to the indexed course and never relocate large recordings.
func (l *Service) StudyCourseSource(ctx context.Context, lecture, rel string) (*os.File, error) {
	if IsStandalone(ctx, lecture) {
		return nil, ErrStudyInvalid
	}
	lec, e := l.Store.Lecture(ctx, lecture)
	if e != nil {
		return nil, e
	}
	course, e := l.Store.Course(ctx, lec.CourseID)
	if e != nil {
		return nil, e
	}
	if course.Dir == "" || !strings.HasPrefix(rel, course.Dir+"/") || path.Clean(rel) != rel || strings.Contains(rel, "\\") {
		return nil, ErrStudyInvalid
	}
	for _, part := range strings.Split(rel, "/") {
		if strings.HasPrefix(part, ".") {
			return nil, ErrStudyInvalid
		}
	}
	rel = l.courses.CurrentCoursewarePath(ctx, rel)
	if !HasCleanCoursePath(course, rel) {
		return nil, ErrStudyInvalid
	}
	root, e := os.OpenRoot(l.Root)
	if e != nil {
		return nil, e
	}
	defer root.Close()
	if e = CheckedStudyDir(root, path.Dir(rel), false); e != nil {
		return nil, e
	}
	st, e := root.Lstat(rel)
	if e != nil {
		return nil, e
	}
	if !st.Mode().IsRegular() {
		return nil, ErrStudyInvalid
	}
	return root.Open(rel)
}

func (l *Service) StudyVideoSource(ctx context.Context, lecture, object string) (*os.File, error) {
	return l.studyMediaFile(ctx, lecture, object)
}

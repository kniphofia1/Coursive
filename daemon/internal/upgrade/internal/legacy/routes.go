package legacy

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"path"
	"regexp"
	"strconv"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
)

type Target struct {
	File
	To   string `json:"to"`
	Role string `json:"role"`
	// Verbatim keeps the source bytes of a text record conversion cannot
	// rewrite, such as a note in an encoding other than UTF-8.
	Verbatim bool `json:"verbatim,omitempty"`
	// External marks an input attached from the device data directory rather
	// than the legacy library root.
	External bool                 `json:"external,omitempty"`
	Space    *spaces.Space        `json:"-"`
	Board    *Board               `json:"-"`
	Chat     *spaces.Conversation `json:"-"`
}

func Media(name string) bool {
	switch strings.ToLower(path.Ext(name)) {
	case ".mp4", ".mov", ".m4v", ".webm", ".mkv", ".avi", ".mp3", ".aac", ".m4a", ".opus", ".flac", ".wav", ".jpg", ".jpeg", ".png", ".pdf", ".webp", ".gif":
		return true
	}
	return false
}

// Deleted files and conflict copies can name cards that no longer exist.
// Keep their exact bytes and original ledger path outside live replication.
func recovery(name string) bool {
	return strings.HasPrefix(name, ".sync-trash/") || strings.HasPrefix(name, ".sync-conflicts/")
}

var localRecord = regexp.MustCompile(`^(study-reading/[a-f0-9]{64}/[a-f0-9]{12}|study-drafts/[a-f0-9]{32}|study-memory)\.json$`)

func (t *Tree) Plan() ([]Target, error) {
	sessions, err := t.sessions()
	if err != nil {
		return nil, err
	}
	targets := make([]Target, 0, len(t.Files))
	preserved := 0
	media := map[string]spaces.Material{}
	paths := map[string]spaces.MaterialPaths{}
	assigned := map[string]spaces.Material{}
	slideNumbers := map[string]int{}
	for _, file := range t.Files {
		if recovery(file.Name) || !strings.HasSuffix(file.Name, "/slides/index.json") {
			continue
		}
		var slides struct {
			Items []struct {
				Idx  int
				File string
			}
		}
		if spaces.Read(t.Root, file.Name, &slides) != nil {
			// Slides keep their file names when the index is unreadable.
			continue
		}
		for _, item := range slides.Items {
			slideNumbers[path.Join(path.Dir(file.Name), item.File)] = item.Idx
		}
	}
	for _, file := range t.Files {
		name := file.Name
		s, board := t.Owner(name)
		if paths[s.ID] == nil {
			paths[s.ID] = spaces.NewMaterialPaths(*s)
		}
		target := Target{File: file, Space: s, Board: board}
		var local, dir string
		if board != nil {
			local = strings.TrimPrefix(name, board.Dir+"/")
			dir = board.Canvas.Dir(*s)
		}
		switch {
		case recovery(name) || strings.HasPrefix(local, "study-canvas.pre-v") || strings.HasSuffix(local, ".pre-v2.json"):
			target = t.preserve(target)
		case t.unreadable(name):
			target = t.preserve(target)
		case localRecord.MatchString(local):
			target.Role, target.To = "record", dir+"/"+local
		case t.Metadata[name] != "":
			target.Role, target.To = "metadata", t.Metadata[name]
		case name == "library.db" || name == "device.db" || name == "learning.db" || strings.HasSuffix(name, ".db-wal"):
			target.Role, target.To = "database", name
		case strings.HasPrefix(local, "study-parts/"):
			target.Role, target.To = "history", dir+"/study-parts"
		case local == "study-canvas.json":
			target.Role, target.To = "single", dir+"/study-parts"
		case strings.HasPrefix(local, "study-conversations/") && strings.HasSuffix(local, ".json") && !strings.HasSuffix(local, ".pre-v2.json"):
			var header struct{ ID string }
			if spaces.Read(t.Root, name, &header) != nil || header.ID == "" {
				target = t.preserve(target)
				preserved++
				break
			}
			target.Chat = &spaces.Conversation{ID: header.ID, SpaceID: s.ID, CanvasID: board.Canvas.ID, Kind: "canvas"}
			target.Role, target.To = "chat", target.Chat.Dir(t.Format, *s)+"/tree.json"
		case strings.HasPrefix(local, "study-drafts/") || strings.HasPrefix(local, "desk-drafts/") || strings.HasPrefix(local, "study-conversations/"):
			target.Role, target.To = "record", dir+"/drafts/"+spaces.Key(t.Format.LibraryID, "draft", local)+path.Ext(local)
		case strings.HasPrefix(name, "agent/sessions/") && strings.HasSuffix(name, ".jsonl"):
			var detached bool
			target, detached, err = t.session(file, sessions)
			if err != nil {
				return nil, err
			}
			if target.Role == "recovery" {
				preserved++
			} else if detached {
				t.detached++
			}
		// Creation receipts and the generated guide keep their root paths in
		// v5; they are not the learner's materials.
		case strings.HasPrefix(name, "agent/") || strings.HasPrefix(name, "data/profile/") || strings.HasPrefix(name, "creation-receipts/") || name == "README.md":
			target.Role, target.To = "record", name
		case name == "schedule.json":
			target.Role, target.To = "schedule", s.Dir()+"/space.json"
		case strings.HasSuffix(name, ".md") && (strings.HasPrefix(name, "notes/") || strings.Contains(name, "/notes/")):
			target.Role, target.To = "record", s.Dir()+"/"+paths[s.ID].Allocate("notes", name, file.Hash)
			t.Links.Aliases["file/"+name] = spaces.URI("space", s.ID)
		case strings.HasPrefix(name, "quizzes/"):
			var q struct {
				Quiz struct {
					Course string `json:"course_id"`
				}
			}
			// An unreadable quiz stays with the folder's owner; conversion
			// preserves it below.
			_ = spaces.Read(t.Root, name, &q)
			if owner := t.Spaces["course:"+q.Quiz.Course]; owner != nil {
				s = owner
			}
			target.Space = s
			target.Role, target.To = "record", s.Dir()+"/"+name
		case strings.HasPrefix(name, "activity/") || name == "activity.json":
			target.Role, target.To = "record", s.Dir()+"/"+name
		case strings.Contains(name, "/canvas-material-receipts/"):
			target.Role, target.To = "receipt", "migration/receipts/"+spaces.Key(t.Format.LibraryID, "receipt", name)+".json"
		default:
			target.Role = "material"
			key := s.ID + "/" + file.Hash
			m, exists := media[key]
			if !exists {
				id := spaces.Key(t.Format.LibraryID, "material", name)
				folder := ""
				if board != nil {
					folder = board.Canvas.Key
				}
				rel := paths[s.ID].Allocate(folder, name, file.Hash)
				m = spaces.Material{SpaceID: s.ID, ID: id, Path: rel, Size: file.Size, Hash: file.Hash}
				if old, ok := assigned[s.Dir()+"/"+rel]; ok {
					m = old
					target.Role = "duplicate"
				} else {
					assigned[s.Dir()+"/"+rel] = m
					s.Materials = append(s.Materials, m)
				}
				if Media(name) {
					media[key] = m
				}
			} else {
				target.Role = "duplicate"
			}
			target.To = s.Dir() + "/" + m.Path
			t.Paths[name] = m
			ref := spaces.URI("material", m.ID)
			t.Links.Aliases["file/"+name] = ref
			if board != nil && board.Lecture != "" {
				lec := board.Lecture
				switch {
				case strings.HasPrefix(local, "courseware/"):
					for _, alias := range []string{name, local, strings.TrimPrefix(local, "courseware/")} {
						t.Links.Aliases["courseware/"+lec+"?file="+alias] = ref
					}
				case strings.HasPrefix(local, "slides/"):
					index := slideNumbers[name]
					if index == 0 {
						index, _ = strconv.Atoi(strings.TrimSuffix(path.Base(local), path.Ext(local)))
					}
					if index > 0 {
						t.Links.Aliases["slide/"+lec+"/"+strconv.Itoa(index)] = ref
					}
				case local == "video.mp4" || strings.HasPrefix(local, "video."):
					t.Links.Aliases["lecture/"+lec] = ref
				}
			}
		}
		target.External = t.IsExternal(file.Name)
		targets = append(targets, target)
	}
	for _, b := range t.Boards {
		if b.Lecture != "" && t.Links.Aliases["lecture/"+b.Lecture] == "" {
			t.Links.Aliases["lecture/"+b.Lecture] = spaces.URI("canvas", b.Canvas.ID)
		}
	}
	if err := t.bindSources(); err != nil {
		return nil, err
	}
	t.separate(targets, &preserved)
	if err := t.repairLinks(targets); err != nil {
		return nil, err
	}
	verbatim, err := t.rehearse(targets, &preserved)
	if err != nil {
		return nil, err
	}
	for _, r := range []Repair{
		{Kind: "conversations_detached", Count: t.detached},
		{Kind: "records_preserved", Count: preserved},
		{Kind: "records_verbatim", Count: verbatim},
	} {
		if r.Count > 0 {
			t.Repairs = append(t.Repairs, r)
		}
	}
	return targets, t.indexCaptures(targets)
}

// preserve keeps a record's exact bytes outside the live library, where
// recovery files go; the backup keeps the original in place as well.
func (t *Tree) preserve(target Target) Target {
	target.Role, target.To, target.Chat = "recovery", "migration/recovery/"+spaces.Key(t.Format.LibraryID, "recovery", target.Name), nil
	return target
}

// separate preserves the later of two records that would land on one
// destination, such as a session copied by a sync conflict.
func (t *Tree) separate(targets []Target, preserved *int) {
	seen := map[string]bool{}
	for i, target := range targets {
		switch target.Role {
		case "history", "single", "duplicate", "metadata", "recovery":
			continue
		}
		if seen[target.To] {
			targets[i] = t.preserve(target)
			*preserved++
			continue
		}
		seen[target.To] = true
	}
}

// rehearse converts every text record as staging will. A conversation that
// cannot be converted is preserved; a note or material keeps its bytes.
func (t *Tree) rehearse(targets []Target, preserved *int) (int, error) {
	verbatim := 0
	for i, target := range targets {
		if target.Role == "schedule" || !t.convertible(target) {
			continue
		}
		if _, err := t.Convert(target); err == nil {
			continue
		} else if errors.Is(err, fs.ErrNotExist) || errors.Is(err, fs.ErrPermission) {
			return 0, err
		}
		switch target.Role {
		case "chat", "session", "record":
			if ext := strings.ToLower(path.Ext(target.Name)); target.Role != "record" || ext == ".json" || ext == ".jsonl" {
				targets[i] = t.preserve(target)
				*preserved++
				continue
			}
		}
		targets[i].Verbatim = true
		verbatim++
	}
	return verbatim, nil
}

// Convert returns the bytes a text record is staged as.
func (t *Tree) Convert(item Target) ([]byte, error) {
	if item.Size > 128<<20 {
		return nil, fmt.Errorf("oversize text record")
	}
	data, err := t.Source(item.Name).ReadFile(item.Name)
	if err != nil {
		return nil, err
	}
	switch strings.ToLower(path.Ext(item.Name)) {
	case ".json":
		return t.Rewrite(item.Board, data)
	case ".jsonl":
		data, err = t.RewriteLog(item.Board, data)
		if err == nil && item.Role == "session" {
			err = spaces.ValidateAssistantLog(item.Chat.ID, data)
		}
		return data, err
	}
	text, err := t.RewriteText(item.Board, string(data))
	return []byte(text), err
}

// RewriteLog converts a JSON Lines log record by record.
func (t *Tree) RewriteLog(board *Board, data []byte) ([]byte, error) {
	var err error
	lines := bytes.Split(data, []byte{'\n'})
	for i, line := range lines {
		if len(bytes.TrimSpace(line)) == 0 {
			continue
		}
		if lines[i], err = t.Rewrite(board, line); err != nil {
			return nil, err
		}
	}
	return bytes.Join(lines, []byte{'\n'}), nil
}

func (t *Tree) AddSchedule(data []byte) error {
	var schedule struct{ Items []json.RawMessage }
	if err := json.Unmarshal(data, &schedule); err != nil {
		return err
	}
	if schedule.Items == nil {
		return fmt.Errorf("missing schedule items")
	}
	for _, item := range schedule.Items {
		var header struct {
			Course string `json:"course_id"`
		}
		if err := json.Unmarshal(item, &header); err != nil {
			return err
		}
		s := t.Spaces["course:"+header.Course]
		if s == nil {
			s = t.Personal
		}
		s.Schedule = append(s.Schedule, item)
	}
	return nil
}

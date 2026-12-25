// Package spaces owns the portable v5 layout. Logical identities never
// double as path components. A graph can be opened without the search index.
package spaces

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"golang.org/x/text/unicode/norm"
)

const Version = 5
const Marker = "library-format.json"

var ErrGraph = errors.New("invalid space graph")

type Format struct {
	Version   int    `json:"version"`
	LibraryID string `json:"libraryId"`
}

func Key(library, kind, id string) string {
	b, _ := json.Marshal([3]string{library, kind, id})
	h := sha256.Sum256(b)
	return hex.EncodeToString(h[:])
}

func validHash(h string) bool {
	if len(h) != 64 {
		return false
	}
	_, err := hex.DecodeString(h)
	return err == nil && strings.ToLower(h) == h
}

func validID(id string) bool {
	return id != "" && len(id) <= 1024 && !strings.ContainsAny(id, "\x00\r\n")
}

type Source struct {
	CourseID  string          `json:"courseId"`
	LectureID string          `json:"lectureId,omitempty"`
	CanvasID  string          `json:"canvasId,omitempty"`
	Provider  string          `json:"provider,omitempty"`
	Metadata  json.RawMessage `json:"metadata,omitempty"`
}

type Material struct {
	ID      string `json:"materialId"`
	SpaceID string `json:"spaceId"`
	Path    string `json:"path"`
	Hash    string `json:"sha256"`
	Size    int64  `json:"size"`
}

type Space struct {
	MergedInto   string            `json:"mergedInto,omitempty"`
	ID           string            `json:"spaceId"`
	Key          string            `json:"spaceKey"`
	Title        string            `json:"title"`
	State        string            `json:"state"`
	Capabilities []string          `json:"capabilities"`
	Course       json.RawMessage   `json:"course,omitempty"`
	Schedule     []json.RawMessage `json:"schedule,omitempty"`
	Sources      []Source          `json:"externalSources,omitempty"`
	Materials    []Material        `json:"materials,omitempty"`
}

func (s Space) Dir() string { return "spaces/" + s.Key }

type Canvas struct {
	ID           string            `json:"canvasId"`
	Key          string            `json:"canvasKey"`
	SpaceID      string            `json:"spaceId"`
	Title        string            `json:"title"`
	Created      int64             `json:"createdAt"`
	Updated      int64             `json:"updatedAt"`
	Pinned       bool              `json:"pinned,omitempty"`
	PackIDs      *[]string         `json:"courseIds,omitempty"`
	LinkedSpaces []string          `json:"linkedSpaces,omitempty"`
	Revisions    map[string]string `json:"revisionAliases,omitempty"`
}

func (c Canvas) Dir(s Space) string { return s.Dir() + "/canvases/" + c.Key }

// SourceDir holds the original files managed by an external source. The
// board itself is a sibling under canvases and can be removed independently.
func (c Canvas) SourceDir(s Space) string { return s.Dir() + "/materials/" + c.Key }

type Conversation struct {
	ID       string `json:"conversationId"`
	SpaceID  string `json:"spaceId"`
	CanvasID string `json:"canvasId,omitempty"`
	Kind     string `json:"kind"`
}

func (c Conversation) Key(f Format) string {
	return Key(f.LibraryID, "conversation", c.CanvasID+"\x00"+c.ID)
}
func (c Conversation) Dir(f Format, s Space) string {
	return s.Dir() + "/conversations/" + c.Key(f)
}

func (f Format) NewSpace(origin, title string) Space {
	id := Key(f.LibraryID, "space", origin)
	return Space{ID: id, Key: DirectoryKey(f.LibraryID, "space-key", id, title), Title: title, State: "active", Capabilities: []string{}}
}
func (f Format) NewCanvas(s Space, id, title string) Canvas {
	return Canvas{ID: id, Key: DirectoryKey(f.LibraryID, "canvas", id, title), SpaceID: s.ID, Title: title}
}

func Write(root *os.Root, name string, v any) error {
	b, err := json.MarshalIndent(v, "", "  ")
	if err != nil {
		return err
	}
	dir, err := vault.Directory(root, path.Dir(name), true)
	if err != nil {
		return err
	}
	defer dir.Close()
	return vault.Publish(dir, path.Base(name), append(b, '\n'))
}

func Read(root *os.Root, name string, v any) error {
	dir, err := vault.Directory(root, path.Dir(name), false)
	if err != nil {
		return err
	}
	defer dir.Close()
	st, err := dir.Lstat(path.Base(name))
	if err != nil {
		return err
	}
	if !st.Mode().IsRegular() || st.Size() > 64<<20 {
		return fmt.Errorf("%w: %s", ErrGraph, name)
	}
	raw, err := dir.ReadFile(path.Base(name))
	if err != nil {
		return err
	}
	return json.Unmarshal(raw, v)
}

func Inspect(root *os.Root) (Format, error) {
	var f Format
	if err := Read(root, Marker, &f); err != nil {
		return f, err
	}
	if f.Version != Version || !validID(f.LibraryID) {
		return f, fmt.Errorf("%w: invalid library marker", ErrGraph)
	}
	return f, nil
}

type Graph struct {
	Format        Format
	Spaces        map[string]Space
	Canvases      map[string]Canvas
	Materials     map[string]Material
	Conversations map[string]Conversation
}

// Open reads only structural records. Content verification is a separate
// operation so normal catalog reads do not hash video files.
func Open(root *os.Root) (*Graph, error) {
	f, err := Inspect(root)
	if err != nil {
		return nil, err
	}
	return Validate(f, func(name string, v any) error { return Read(root, name, v) }, func(dir, leaf string, fn func(string) error) error { return visit(root, dir, leaf, fn) })
}

// Validate shares the same graph checks between a projected transfer and
// a local open. The callbacks only expose structural records.
func Validate(f Format, read func(string, any) error, walk func(string, string, func(string) error) error) (*Graph, error) {
	if f.Version != Version || !validID(f.LibraryID) {
		return nil, ErrGraph
	}
	assistantIDs := map[string]bool{}
	g := &Graph{f, map[string]Space{}, map[string]Canvas{}, map[string]Material{}, map[string]Conversation{}}
	err := walk("spaces", "space.json", func(name string) error {
		var s Space
		if err := read(name, &s); err != nil {
			return err
		}
		if !validID(s.ID) || !matchesKey(s.Key, f.LibraryID, "space-key", s.ID) || s.Dir() != path.Dir(name) || g.Spaces[s.ID].ID != "" {
			return ErrGraph
		}
		switch s.State {
		case "active", "archived", "trashed":
		default:
			return ErrGraph
		}
		g.Spaces[s.ID] = s
		paths := map[string]bool{}
		for _, m := range s.Materials {
			if !validID(m.ID) || m.SpaceID != s.ID || g.Materials[m.ID].ID != "" || !validMaterialPath(m.Path) || strings.ContainsAny(m.Path, "\\:\x00") || paths[folded(m.Path)] || m.Size < 0 || !validHash(m.Hash) {
				return ErrGraph
			}
			paths[folded(m.Path)] = true
			g.Materials[m.ID] = m
		}
		err := walk(s.Dir()+"/canvases", "canvas.json", func(name string) error {
			var c Canvas
			if err := read(name, &c); err != nil {
				return err
			}
			if !validID(c.ID) || c.SpaceID != s.ID || !matchesKey(c.Key, f.LibraryID, "canvas", c.ID) || c.Dir(s) != path.Dir(name) || g.Canvases[c.ID].ID != "" {
				return ErrGraph
			}
			g.Canvases[c.ID] = c
			return nil
		})
		if err != nil {
			return err
		}
		for _, external := range s.Sources {
			if external.CanvasID != "" && g.Canvases[external.CanvasID].SpaceID != s.ID {
				return ErrGraph
			}
		}
		return walk(s.Dir()+"/conversations", "conversation.json", func(name string) error {
			var c Conversation
			if err := read(name, &c); err != nil {
				return err
			}
			if !validID(c.ID) || c.SpaceID != s.ID || c.Dir(f, s) != path.Dir(name) || g.Conversations[c.Key(f)].ID != "" || c.CanvasID != "" && g.Canvases[c.CanvasID].SpaceID != s.ID {
				return ErrGraph
			}
			switch c.Kind {
			case "assistant":
				if assistantIDs[c.ID] {
					return ErrGraph
				}
				assistantIDs[c.ID] = true
			case "canvas":
				if c.CanvasID == "" {
					return ErrGraph
				}
			default:
				return ErrGraph
			}
			g.Conversations[c.Key(f)] = c
			return nil
		})
	})
	if err != nil {
		return nil, err
	}
	for _, c := range g.Canvases {
		for _, id := range c.LinkedSpaces {
			if g.Spaces[id].ID == "" {
				return nil, ErrGraph
			}
		}
	}
	return g, nil
}
func visit(root *os.Root, dir, file string, read func(string) error) error {
	d, err := vault.Directory(root, dir, false)
	// File transports omit empty directories. A referenced but missing child
	// still fails the source and conversation closure checks in Open.
	if errors.Is(err, fs.ErrNotExist) && dir != "spaces" {
		return nil
	}
	if err != nil {
		return err
	}
	defer d.Close()
	entries, err := fs.ReadDir(d.FS(), ".")
	if err != nil {
		return err
	}
	for _, entry := range entries {
		if strings.HasPrefix(entry.Name(), ".") {
			continue
		}
		if !entry.IsDir() {
			return fmt.Errorf("%w: %s/%s", ErrGraph, dir, entry.Name())
		}
		name := dir + "/" + norm.NFC.String(entry.Name()) + "/" + file
		if err := read(name); err != nil {
			if errors.Is(err, fs.ErrNotExist) && vault.PruneShell(d, entry.Name()) {
				continue
			}
			return fmt.Errorf("%s: %w", name, err)
		}
	}
	return nil
}

package spaces

import (
	"bytes"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"io/fs"
	"maps"
	"os"
	"path"
	"strings"
	"unicode/utf8"

	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

// Assistant sessions have a global opaque identity. Canvas chat IDs, in
// contrast, are local to the canvas and must never shadow an assistant.
const AssistantLimit = 64 << 20

var ErrStaleConversation = errors.New("conversation changed during save")

type AssistantLog struct {
	Conversation
	Revision string `json:"revision"`
	CourseID string `json:"courseId,omitempty"`
	Name     string `json:"name,omitempty"`
	First    string `json:"firstMessage"`
	Messages int    `json:"messageCount"`
	Modified int64  `json:"modified"`
	Log      string `json:"log,omitempty"`
}

func (g *Graph) assistant(id string) (Conversation, bool, error) {
	if !validID(id) {
		return Conversation{}, false, ErrGraph
	}
	var found Conversation
	for _, c := range g.Conversations {
		if c.Kind != "assistant" || c.ID != id {
			continue
		}
		if found.ID != "" {
			return Conversation{}, false, ErrGraph
		}
		found = c
	}
	return found, found.ID != "", nil
}

// HasAssistant distinguishes an imported opaque ID from a request to
// allocate a new session grant. It does not open any transcript files.
func (g *Graph) HasAssistant(id string) bool {
	_, found, err := g.assistant(id)
	return found && err == nil
}

func fingerprint(raw []byte) string {
	sum := sha256.Sum256(raw)
	return hex.EncodeToString(sum[:])
}

// ValidateAssistantLog checks a migration or sync candidate before publication.
// It also applies to archived and trashed owners, without making them visible.
func ValidateAssistantLog(id string, raw []byte) error {
	_, err := describe(Conversation{ID: id}, raw)
	return err
}

// Parse one JSON object per line. A damaged file must not be opened as a
// fresh session or rewritten with a truncated branch.
func describe(c Conversation, raw []byte) (AssistantLog, error) {
	var out AssistantLog
	if len(raw) == 0 || len(raw) > AssistantLimit || !utf8.Valid(raw) {
		return out, ErrGraph
	}
	header := false
	for line := range bytes.Lines(raw) {
		if len(bytes.TrimSpace(line)) == 0 {
			continue
		}
		var e struct {
			Type, ID, Name string
			Message        struct {
				Role    string
				Content json.RawMessage
			}
		}
		if json.Unmarshal(line, &e) != nil {
			return out, ErrGraph
		}
		if !header {
			if e.Type != "session" || e.ID != c.ID {
				return out, ErrGraph
			}
			header = true
			continue
		}
		switch e.Type {
		case "session":
			return out, ErrGraph
		case "session_info":
			out.Name = e.Name
		case "message":
			out.Messages++
			if e.Message.Role != "user" || out.First != "" {
				continue
			}
			if json.Unmarshal(e.Message.Content, &out.First) != nil {
				var blocks []struct{ Type, Text string }
				if json.Unmarshal(e.Message.Content, &blocks) == nil {
					for _, b := range blocks {
						if b.Type == "text" {
							out.First = b.Text
							break
						}
					}
				}
			}
			if strings.HasPrefix(out.First, "<context>") {
				if _, after, ok := strings.Cut(out.First, "</context>"); ok {
					out.First = strings.TrimSpace(after)
				}
			}
			if r := []rune(out.First); len(r) > 120 {
				out.First = string(r[:120])
			}
		}
	}
	if !header {
		return out, ErrGraph
	}
	out.Conversation = c
	out.Revision = fingerprint(raw)
	return out, nil
}

func (g *Graph) Assistant(root *os.Root, id string) (AssistantLog, error) {
	c, ok, err := g.assistant(id)
	if err != nil {
		return AssistantLog{}, err
	}
	if !ok {
		return AssistantLog{}, fs.ErrNotExist
	}
	return g.readAssistant(root, c, true)
}

func (g *Graph) AssistantList(root *os.Root) ([]AssistantLog, error) {
	result := []AssistantLog{}
	for _, c := range g.Conversations {
		if c.Kind != "assistant" || g.Spaces[c.SpaceID].State == "trashed" {
			continue
		}
		log, err := g.readAssistant(root, c, false)
		if err != nil {
			return nil, err
		}
		result = append(result, log)
	}
	return result, nil
}

func (g *Graph) readAssistant(root *os.Root, c Conversation, body bool) (AssistantLog, error) {
	s := g.Spaces[c.SpaceID]
	if s.State == "trashed" {
		return AssistantLog{}, fs.ErrNotExist
	}
	f, err := vault.OpenFile(root, c.Dir(g.Format, s)+"/turns.jsonl")
	if err != nil {
		return AssistantLog{}, err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return AssistantLog{}, err
	}
	raw, err := io.ReadAll(io.LimitReader(f, AssistantLimit+1))
	if err != nil {
		return AssistantLog{}, err
	}
	out, err := describe(c, raw)
	if err != nil {
		return AssistantLog{}, err
	}
	out.Modified = info.ModTime().UnixMilli()
	for _, source := range s.Sources {
		if source.CourseID != "" && source.LectureID == "" {
			out.CourseID = source.CourseID
			break
		}
	}
	if body {
		out.Log = string(raw)
	}
	return out, nil
}

// ChangeAssistant stages the next immutable file before locking publication.
// The conversation owner and file identity pin the entry across unrelated edits.
// A nil replacement explicitly removes the selected conversation.
func (c *Catalog) ChangeAssistant(root *os.Root, id, course, expected string, raw []byte) (string, error) {
	g := c.Snapshot()
	conv, exists, err := g.assistant(id)
	if err != nil {
		return "", err
	}
	if !exists {
		if expected != "" || raw == nil {
			return "", ErrStaleConversation
		}
		s := g.Personal()
		if course != "" {
			owner, found := g.Course(course)
			if !found {
				return "", ErrGraph
			}
			s = owner
		}
		conv = Conversation{ID: id, Kind: "assistant", SpaceID: s.ID}
	}
	space, ok := g.Spaces[conv.SpaceID]
	if !ok || space.State == "trashed" {
		return "", ErrGraph
	}
	key := conv.Key(g.Format)
	if other, found := g.Conversations[key]; found && other != conv {
		return "", ErrGraph
	}
	dir := conv.Dir(g.Format, space)
	parent := path.Dir(dir)
	logPath := dir + "/turns.jsonl"
	var revision string
	if raw != nil {
		summary, e := describe(conv, raw)
		if e != nil {
			return "", e
		}
		revision = summary.Revision
	}
	var previous fs.FileInfo
	if exists {
		previous, err = root.Lstat(logPath)
		if err != nil {
			return "", err
		}
		cur, e := g.readAssistant(root, conv, false)
		if e != nil {
			return "", e
		}
		if raw != nil && cur.Revision == revision {
			return revision, nil
		}
		if cur.Revision != expected {
			return "", ErrStaleConversation
		}
	}
	if err = vault.At(root).MkdirAll(parent, 0700); err != nil {
		return "", err
	}
	stage := parent + "/.pending-" + rand.Text()
	if raw != nil {
		if err = vault.At(root).Mkdir(stage, 0700); err != nil {
			return "", err
		}
		defer vault.At(root).RemoveAll(stage)
		if !exists {
			if err = Write(root, stage+"/conversation.json", conv); err != nil {
				return "", err
			}
		}
		if err = vault.Publish(root, stage+"/turns.jsonl", raw); err != nil {
			return "", err
		}
	}
	err = func() error {
		c.publish.Lock()
		defer c.publish.Unlock()
		current := c.Snapshot()
		if current != g {
			owner, present := current.Spaces[space.ID]
			now, found, e := current.assistant(id)
			if e != nil || current.Format != g.Format || !present || owner.Key != space.Key || owner.State == "trashed" || found != exists || (found && now != conv) || (!found && current.Conversations[key].ID != "") {
				return ErrStaleConversation
			}
			if !exists && course != "" {
				if bound, ok := current.Course(course); !ok || bound.ID != space.ID {
					return ErrStaleConversation
				}
			}
			g = current
		}
		if exists {
			now, e := root.Lstat(logPath)
			if e != nil || !os.SameFile(now, previous) || now.Size() != previous.Size() || !now.ModTime().Equal(previous.ModTime()) {
				return ErrStaleConversation
			}
			if raw != nil {
				return vault.At(root).Rename(stage+"/turns.jsonl", logPath)
			}
		} else if _, e := root.Lstat(dir); !errors.Is(e, fs.ErrNotExist) {
			return ErrStaleConversation
		}
		next := *g
		next.Conversations = maps.Clone(g.Conversations)
		if raw == nil {
			if err := vault.At(root).Rename(dir, stage); err != nil {
				return err
			}
			delete(next.Conversations, key)
		} else {
			if err := vault.At(root).Rename(stage, dir); err != nil {
				return err
			}
			next.Conversations[key] = conv
		}
		c.current.Store(&next)
		return nil
	}()
	if err != nil {
		return "", err
	}
	if raw == nil {
		if err = vault.At(root).RemoveAll(stage); err != nil {
			return "", err
		}
	}
	if exists && raw != nil {
		// A replacement changes the child directory, not the collection.
		parent = dir
	}
	d, err := vault.Directory(root, parent, false)
	if err != nil {
		return "", err
	}
	defer d.Close()
	return revision, vault.Sync(d)
}

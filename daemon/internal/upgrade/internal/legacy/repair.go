package legacy

import (
	"bytes"
	"net/url"
	"path"
	"slices"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
)

// Notes, transcripts and chats can cite slides that were never downloaded,
// lectures, files, notes and canvases deleted since, or link kinds no
// version defined. Each such link is pointed at the nearest target that
// still exists and kept as a read-only alias, like any other legacy link.
// Plan runs this, so verification replays it exactly.
func (t *Tree) repairLinks(targets []Target) error {
	redirected := map[string]int{}
	reach := t.reachable()
	visit := func(b *Board, text string) {
		for _, raw := range spaces.Links(t.contextual(b, text)) {
			if resolved, err := t.Links.Resolve(raw); err == nil && reach(resolved) {
				continue
			}
			kind, key, to := t.fallback(raw)
			if key == "" || t.Links.Aliases[key] != "" {
				continue
			}
			t.Links.Aliases[key] = to
			redirected[kind]++
		}
	}
	for _, target := range targets {
		mode := t.linkScanMode(target)
		if mode == "" {
			continue
		}
		data, err := t.Source(target.Name).ReadFile(target.Name)
		if err != nil {
			return err
		}
		if !bytes.Contains(data, []byte("coursive://")) {
			continue
		}
		if mode == "text" {
			visit(target.Board, string(data))
			continue
		}
		records := [][]byte{data}
		if mode == "jsonl" {
			records = bytes.Split(data, []byte{'\n'})
		}
		for _, record := range records {
			// Malformed records are preserved by Plan with their own repair.
			if v, err := decode(record); err == nil {
				walkStrings(v, func(text string, verbatim bool) {
					// Quoted text keeps its spelling, so it has no lecture context.
					if verbatim {
						visit(nil, text)
					} else {
						visit(target.Board, text)
					}
				})
			}
		}
	}
	kinds := make([]string, 0, len(redirected))
	for kind := range redirected {
		kinds = append(kinds, kind)
	}
	slices.Sort(kinds)
	for _, kind := range kinds {
		t.Repairs = append(t.Repairs, Repair{Kind: "links_redirected", Missing: kind, Count: redirected[kind]})
	}
	return nil
}

// convertible reports whether staging rewrites a target's text.
func (t *Tree) convertible(target Target) bool {
	ext := strings.ToLower(path.Ext(target.Name))
	switch target.Role {
	case "recovery", "receipt", "database", "history", "single", "duplicate", "metadata":
		return false
	}
	return !target.Verbatim && slices.Contains([]string{".json", ".jsonl", ".md", ".txt", ".srt"}, ext)
}

// linkScanMode reports how repairLinks should inspect a target's links,
// including canvas documents ("single" and "history") rewritten by WriteBoard.
func (t *Tree) linkScanMode(target Target) string {
	if target.Size > 128<<20 {
		return ""
	}
	switch target.Role {
	case "single":
		return "json"
	case "history":
		if strings.Contains(target.Name, "/study-parts/ink/") || strings.Contains(target.Name, "/study-parts/orders/") {
			return ""
		}
		if strings.Contains(target.Name, "/study-parts/bodies/") {
			return "text"
		}
		return "json"
	}
	if !t.convertible(target) {
		return ""
	}
	switch strings.ToLower(path.Ext(target.Name)) {
	case ".json":
		return "json"
	case ".jsonl":
		return "jsonl"
	default:
		return "text"
	}
}

// reachable reports whether a resolved link names something the staged
// library will contain. An object inside a canvas may be gone, as it may
// in any live library; the canvas itself must exist.
func (t *Tree) reachable() func(string) bool {
	known := map[string]bool{}
	for _, s := range t.DistinctSpaces() {
		known["space/"+s.ID] = true
		for _, m := range s.Materials {
			known["material/"+m.ID] = true
		}
	}
	for _, b := range t.Boards {
		known["canvas/"+b.Canvas.ID] = true
	}
	return func(link string) bool {
		u, err := url.Parse(link)
		if err != nil {
			return false
		}
		first, rest, _ := strings.Cut(strings.TrimPrefix(u.EscapedPath(), "/"), "/")
		id, err := url.PathUnescape(first)
		if err != nil || id == "" {
			return false
		}
		if u.Host != "canvas" && rest != "" {
			return false
		}
		if u.Host == "note" {
			return t.NoteExists(id)
		}
		return known[u.Host+"/"+id]
	}
}

// NoteExists reports whether a note with this ID is in the library. Notes
// are stored as "<title>-<id>.md" or "<id>.md" in a notes folder.
func (t *Tree) NoteExists(id string) bool {
	if id == "" || strings.ContainsAny(id, "/\\") {
		return false
	}
	if !t.noteStemsReady {
		for _, f := range t.Files {
			if t.unreadable(f.Name) || !strings.HasSuffix(f.Name, ".md") || !(strings.HasPrefix(f.Name, "notes/") || strings.Contains(f.Name, "/notes/")) {
				continue
			}
			t.noteStems = append(t.noteStems, strings.TrimSuffix(path.Base(f.Name), ".md"))
		}
		t.noteStemsReady = true
	}
	for _, stem := range t.noteStems {
		if stem == id || strings.HasSuffix(stem, "-"+id) {
			return true
		}
	}
	return false
}

// contextual gives a "seek" link, which meant the lecture on screen, the
// lecture of the canvas its text belongs to.
func (t *Tree) contextual(b *Board, text string) string {
	if b == nil || b.Lecture == "" || !strings.Contains(text, "coursive://seek") {
		return text
	}
	lecture := "coursive://lecture/" + url.PathEscape(b.Lecture)
	return strings.NewReplacer("coursive://seek/?", lecture+"?", "coursive://seek?", lecture+"?").Replace(text)
}

// RewriteText resolves the links in plain text, such as a note.
func (t *Tree) RewriteText(b *Board, text string) (string, error) {
	return t.Links.Rewrite(t.contextual(b, text))
}

// fallback names the alias key Resolve looks up for raw and the closest
// surviving target, or an empty key when raw has no safe fallback.
func (t *Tree) fallback(raw string) (kind, key, to string) {
	u, err := url.Parse(raw)
	if err != nil || u.Scheme != "coursive" {
		return "", "", ""
	}
	key, err = spaces.AliasKey(raw)
	if err != nil {
		return "", "", ""
	}
	host := strings.ToLower(u.Host)
	first, _, _ := strings.Cut(strings.TrimPrefix(u.Path, "/"), "/")
	personal := spaces.URI("space", t.Personal.ID)
	switch host {
	case "slide", "lecture", "courseware":
	case "file":
		owner, _ := t.Owner(strings.TrimPrefix(u.Path, "/"))
		return host, key, spaces.URI("space", owner.ID)
	case "course", "note":
		return host, key, personal
	case "notebook", "canvas":
		// A canvas deleted since; its objects went with it.
		return "canvas", key, personal
	case "material":
		// The old desk cited a file by the canvas that held it.
		for _, alias := range []string{"canvas/" + first, "notebook/" + first} {
			if to := t.Links.Aliases[alias]; to != "" {
				return "file", key, to
			}
		}
		return "file", key, personal
	case "seek":
		// A seek outside any lecture's canvas has no lecture to play.
		return "lecture", key, personal
	default:
		// A kind no version of Coursive defined, such as a model's guess
		// "coursive://asset/..." in its reasoning, has nothing to open.
		return "link", key, personal
	}
	// A lecture's media or canvas, else the Space its folder belonged to.
	to = t.Links.Aliases["lecture/"+first]
	if to == "" {
		to = personal
		for dir, b := range t.Boards {
			if b.Lecture == first {
				to = spaces.URI("space", t.Owners[dir].ID)
			}
		}
	}
	return host, key, to
}

func walkStrings(v any, visit func(text string, verbatim bool)) {
	walk(v, false, visit)
}

func walk(v any, verbatim bool, visit func(string, bool)) {
	switch v := v.(type) {
	case []any:
		for _, item := range v {
			walk(item, verbatim, visit)
		}
	case object:
		for key, item := range v {
			walk(item, verbatim || opaque(key), visit)
		}
	case string:
		visit(v, verbatim)
	}
}

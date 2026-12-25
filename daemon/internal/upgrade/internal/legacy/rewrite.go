package legacy

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net/url"
	"strconv"
	"strings"
	"unicode/utf16"
	"unicode/utf8"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
)

type object = map[string]any

func decode(raw []byte) (any, error) {
	if !utf8.Valid(raw) {
		return nil, fmt.Errorf("invalid UTF-8")
	}
	d := json.NewDecoder(bytes.NewReader(raw))
	d.UseNumber()
	var v any
	if err := d.Decode(&v); err != nil {
		return nil, err
	}
	if d.Decode(new(any)) != io.EOF {
		return nil, fmt.Errorf("invalid trailing JSON")
	}
	return v, nil
}

func (t *Tree) IndexBoard(b *Board, doc []byte) error {
	b.Objects = map[string]string{}
	b.cards, b.strokes = map[string]bool{}, map[string]bool{}
	var d struct {
		Strokes []struct{ ID string }
		Objects []struct {
			ID, Source, Path string
			Original         string `json:"original_path"`
		}
	}
	if err := json.Unmarshal(doc, &d); err != nil {
		return err
	}
	for _, stroke := range d.Strokes {
		b.strokes[stroke.ID] = true
	}
	for _, card := range d.Objects {
		b.cards[card.ID] = true
		for _, name := range []string{card.Source, card.Path, card.Original} {
			if m, ok := t.Paths[name]; ok {
				b.Objects[card.ID] = m.ID
				break
			}
		}
		if card.ID == "lecture" {
			u, err := url.Parse(t.Links.Aliases["lecture/"+b.Lecture])
			if err == nil && u.Host == "material" {
				b.Objects[card.ID] = strings.TrimPrefix(u.Path, "/")
			}
		}
	}
	return nil
}

func (t *Tree) Rewrite(b *Board, raw []byte) ([]byte, error) {
	v, err := decode(raw)
	if err != nil {
		return nil, err
	}
	result, err := t.transform(b, v)
	if err != nil {
		return nil, err
	}
	return json.Marshal(result)
}

func (t *Tree) transform(b *Board, value any) (any, error) {
	switch v := value.(type) {
	case []any:
		for i, item := range v {
			next, err := t.transform(b, item)
			if err != nil {
				return nil, err
			}
			v[i] = next
		}
	case object:
		if v["task"] == "propose_outline" {
			delete(v, "task")
		}
		if v["offset_unit"] == "rune" {
			original := str(v["path"])
			if v["representation"] == "parsed_markdown" {
				prefix := original + ".parsed/"
				var parsed string
				for _, f := range t.Files {
					if strings.HasPrefix(f.Name, prefix) && strings.HasSuffix(f.Name, ".md") {
						if parsed != "" {
							return nil, fmt.Errorf("ambiguous parsed text for %s", original)
						}
						parsed = f.Name
					}
				}
				original = parsed
			}
			raw, e := t.Root.ReadFile(original)
			if e != nil || !utf8.Valid(raw) {
				return nil, fmt.Errorf("cannot verify historical evidence offsets for %s", original)
			}
			chars := []rune(string(raw))
			for _, key := range []string{"offset", "end", "next_offset"} {
				if n, ok := v[key].(json.Number); ok {
					offset, e := strconv.Atoi(string(n))
					if e != nil || offset < 0 || offset > len(chars) {
						return nil, fmt.Errorf("invalid historical text range")
					}
					v[key] = len(utf16.Encode(chars[:offset]))
				}
			}
			v["offset_unit"] = "utf16"
		}
		for key, item := range v {
			if opaque(key) {
				continue
			}
			switch key {
			case "source", "original", "representation", "original_path", "path", "course_path", "file":
				if m, ok := t.Paths[str(item)]; ok {
					if b != nil && m.SpaceID != b.Canvas.SpaceID {
						return nil, fmt.Errorf("cross-Space path %q", item)
					}
					v[key] = m.Path
					continue
				}
			}
			next, err := t.transform(b, item)
			if err != nil {
				return nil, err
			}
			v[key] = next
		}
		if id := str(v["object_id"]); id != "" && (v["kind"] != nil || v["first_page"] != nil) {
			board := b
			if w := str(v["workspace_id"]); w != "" {
				if b == nil || (w != b.Canvas.ID && w != b.Lecture && b.Dir != "notebooks/"+w) {
					board = nil
					for _, candidate := range t.Boards {
						if candidate.Canvas.ID == w || candidate.Lecture == w || candidate.Dir == "notebooks/"+w {
							if board != nil {
								return nil, fmt.Errorf("ambiguous workspace %q", w)
							}
							board = candidate
						}
					}
				}
			}
			if board == nil {
				return nil, fmt.Errorf("no owner for anchor %q", id)
			}
			v["spaceId"], v["canvasId"], v["objectId"] = board.Canvas.SpaceID, board.Canvas.ID, id
			delete(v, "snapshotMaterialId")
			delete(v, "snapshotPage")
			if m := board.Snapshot(v); m != "" {
				v["snapshotMaterialId"] = m
				if board.CapturedPage(v) {
					v["snapshotPage"] = true
				}
			}
			if m := board.Objects[id]; m != "" {
				v["materialId"] = m
			}
			delete(v, "workspace_id")
			delete(v, "object_id")
		}
		if result, ok := v["result"].(object); ok {
			if proposal, exists := result["outline_proposal"]; exists {
				outline, ok := proposal.(object)
				if !ok {
					return nil, fmt.Errorf("invalid historical outline")
				}
				text, err := readableOutline(outline, result)
				if err != nil {
					return nil, err
				}
				v["answer"] = str(v["answer"]) + "\n\n" + text
				result["archived"] = true
				delete(result, "outline_proposal")
			}
		}
	case string:
		if strings.Contains(v, "coursive://") {
			return t.RewriteText(b, v)
		}
	}
	return value, nil
}

// Identity and quoted evidence keep their exact historical text.
func opaque(key string) bool {
	switch key {
	case "id", "object_id", "stroke_ids", "fingerprint", "quote", "conversation_id", "canvas_id":
		return true
	}
	return false
}

func str(v any) string { s, _ := v.(string); return s }
func list(v any) []any { a, _ := v.([]any); return a }

// Archived suggestions become ordinary readable turns. Keep the original
// evidence array, including verified excerpts and unrecognized extensions.
func readableOutline(p, result object) (string, error) {
	var out strings.Builder
	refs := map[string]object{}
	evidence := list(result["evidence"])
	for _, raw := range evidence {
		row, _ := raw.(object)
		refs[str(row["id"])] = row
	}
	cite := func(item object) error {
		for _, id := range list(item["evidence_ids"]) {
			if refs[str(id)] == nil {
				return fmt.Errorf("missing evidence %v", id)
			}
			fmt.Fprintf(&out, " [^%s]", id)
		}
		return nil
	}
	fmt.Fprintf(&out, "# %s\n", str(p["title"]))
	for _, raw := range list(p["sections"]) {
		section, ok := raw.(object)
		if !ok {
			return "", fmt.Errorf("malformed outline section")
		}
		fmt.Fprintf(&out, "\n## %s\n", str(section["heading"]))
		for _, entry := range list(section["items"]) {
			item, ok := entry.(object)
			if !ok {
				return "", fmt.Errorf("malformed outline item")
			}
			fmt.Fprintf(&out, "\n- %s", str(item["text"]))
			if choice := str(item["choice_text"]); choice != "" {
				fmt.Fprintf(&out, "\n  %s", choice)
			}
			if err := cite(item); err != nil {
				return "", err
			}
			if a, ok := item["anchor"].(object); ok {
				source := str(item["source_id"])
				if source == "" {
					source = str(item["id"])
				}
				id := source
				if refs[id] == nil {
					for i := 1; i <= 999; i++ {
						candidate := fmt.Sprintf("e%d", i)
						if refs[candidate] == nil {
							id = candidate
							break
						}
					}
					if refs[id] != nil || id == "" {
						return "", fmt.Errorf("evidence id limit")
					}
					label := str(item["text"])
					if len(label) > 400 {
						label = "待确认的引用"
					}
					ref := object{"id": id, "anchor": a, "kind": "visual_observation", "label": label, "status": "unavailable", "source_id": source}
					refs[id] = ref
					evidence = append(evidence, ref)
				}
				fmt.Fprintf(&out, " [^%s]", id)
			}
			out.WriteString("\n")
		}
	}
	for _, group := range []struct{ key, title string }{{"conflicts", "资料分歧"}, {"unresolved_questions", "待解问题"}, {"missing_sources", "缺失资料"}} {
		rows := list(p[group.key])
		if len(rows) == 0 {
			continue
		}
		fmt.Fprintf(&out, "\n## %s\n", group.title)
		for _, val := range rows {
			if row, ok := val.(object); ok {
				fmt.Fprintf(&out, "\n- %s", str(row["text"]))
				if err := cite(row); err != nil {
					return "", err
				}
			} else {
				fmt.Fprintf(&out, "\n- %v", val)
			}
			out.WriteString("\n")
		}
	}
	result["evidence"] = evidence
	for _, raw := range evidence {
		e, _ := raw.(object)
		a, _ := e["anchor"].(object)
		fmt.Fprintf(&out, "\n[^%s]: %s %s", str(e["id"]), str(e["label"]), str(a["quote"]))
		if canvas, card := str(a["canvasId"]), str(a["objectId"]); canvas != "" && card != "" {
			link := spaces.URI("canvas", canvas, card)
			if a["kind"] == "ink" {
				link += "?ink=1"
			}
			fmt.Fprintf(&out, " [来源](%s)", link)
		}
	}
	return out.String(), nil
}

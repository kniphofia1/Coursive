// Package canvasfiles encodes a portable study canvas as independently versioned
// local files. References are scoped to portable workspace material.
package canvasfiles

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"slices"

	"strings"
	"unicode/utf8"
)

const DocumentLimit = 32 << 20
const maxInkBatch = 64

var ErrInvalid = errors.New("invalid canvas file set")
var ErrIncomplete = errors.New("incomplete canvas change")
var ErrConflict = errors.New("canvas changed since it was read")

func digest(b []byte) string { sum := sha256.Sum256(b); return hex.EncodeToString(sum[:]) }
func validHash(s string) bool {
	if len(s) != 64 {
		return false
	}
	for _, ch := range s {
		if !(ch >= '0' && ch <= '9' || ch >= 'a' && ch <= 'f') {
			return false
		}
	}
	return true
}

type document = map[string]json.RawMessage
type record struct {
	SchemaVersion int `json:"schemaVersion,omitempty"`
	id            string
	order         int
	Value         document `json:"value"`
	Body          string   `json:"body,omitempty"`
}

// Parts in a change refer to immutable files by digest. A card carries the
// digest of its own Markdown so both halves of a recovered version agree.
type snapshot struct {
	parts map[string]string
	files map[string][]byte
}

func newSnapshot() snapshot { return snapshot{map[string]string{}, map[string][]byte{}} }
func blobPath(key, hash string) string {
	if strings.HasPrefix(key, "ink/") {
		return "ink/" + hash[:2] + "/" + hash + ".json"
	}
	ext := ".json"
	if strings.HasPrefix(key, "bodies/") {
		ext = ".md"
	}
	return key + "/" + hash + ext
}
func (s snapshot) blob(key string, value []byte) string {
	sum := digest(value)
	s.files[blobPath(key, sum)] = value
	return sum
}
func (s snapshot) put(key string, value any) error {
	b, err := json.Marshal(value)
	if err != nil {
		return err
	}
	s.parts[key] = s.blob(key, b)
	return nil
}

var groups = []struct {
	field, dir string
	limit      int
}{
	{"desk_decisions", "decisions", 65536}, {"objects", "cards", 2000}, {"connections", "edges", 20000}, {"plugin_objects", "plugins", 2000}, {"strokes", "ink", 30000},
	{"ink_beautify", "presentations", 30000},
}

func encode(raw []byte, previous View, retainInk bool) (snapshot, error) {
	s := newSnapshot()
	if len(raw) > DocumentLimit || !utf8.Valid(raw) {
		return s, ErrInvalid
	}
	var board document
	if err := json.Unmarshal(raw, &board); err != nil {
		return s, err
	}
	if board == nil || board["version"] == nil || board["layers"] == nil {
		return s, ErrInvalid
	}
	var prior struct {
		Cards   []document `json:"objects"`
		Strokes []document `json:"strokes"`
	}
	if previous.Document != nil {
		if err := json.Unmarshal(previous.Document, &prior); err != nil {
			return s, err
		}
	}
	for _, group := range groups {
		if (group.dir == "ink" || group.dir == "presentations") && retainInk {
			for key, hash := range previous.parts {
				if strings.HasPrefix(key, group.dir+"/") || key == "orders/"+group.dir {
					s.parts[key] = hash
				}
			}
			board[group.field] = json.RawMessage("[]")
			continue
		}
		value, ok := board[group.field]
		if !ok || bytes.Equal(bytes.TrimSpace(value), []byte("null")) {
			continue
		}
		var rows []document
		if err := json.Unmarshal(value, &rows); err != nil || len(rows) > group.limit {
			return s, ErrInvalid
		}
		board[group.field] = json.RawMessage("[]")
		seen := map[string]bool{}
		order := make([]string, 0, len(rows))
		priorRows := map[string]document{}
		switch group.dir {
		case "cards":
			for _, row := range prior.Cards {
				priorRows[stringField(row, "id")] = row
			}
		case "ink":
			for _, row := range prior.Strokes {
				priorRows[stringField(row, "id")] = row
			}
		}
		var changedInk []document
		for _, row := range rows {
			var id string
			if json.Unmarshal(row["id"], &id) != nil || id == "" || len(id) > 512 || seen[id] {
				return s, ErrInvalid
			}
			seen[id] = true
			inheritExtensions(row, priorRows[id], group.dir == "ink")
			order = append(order, id)
			key := digest([]byte(id))
			r := record{SchemaVersion: SchemaVersion, Value: row}
			if group.dir == "ink" {
				canonical, err := json.Marshal(row)
				if err != nil {
					return s, err
				}
				priorInk, err := json.Marshal(priorRows[id])
				if err != nil {
					return s, err
				}
				if old := previous.parts["ink/"+key]; old != "" && bytes.Equal(canonical, priorInk) {
					s.parts["ink/"+key] = old
				} else {
					changedInk = append(changedInk, row)
				}
				continue
			}
			if group.dir == "cards" {
				if err := writeCard(row); err != nil {
					return s, err
				}
			}
			if text, ok := row["text"]; ok && group.dir == "cards" {
				var body string
				if err := json.Unmarshal(text, &body); err != nil || bytes.Equal(text, []byte("null")) {
					return s, ErrInvalid
				}
				r.Body = s.blob("bodies/"+key, []byte(body))
				delete(row, "text")
			}
			if err := s.put(group.dir+"/"+key, r); err != nil {
				return s, err
			}
		}
		if len(order) > 0 {
			if err := s.put("orders/"+group.dir, orderRecord{SchemaVersion, order}); err != nil {
				return s, err
			}
		}
		for start := 0; start < len(changedInk); start += maxInkBatch {
			batch := changedInk[start:min(start+maxInkBatch, len(changedInk))]
			data, err := json.Marshal(inkRecord{SchemaVersion, batch})
			if err != nil {
				return s, err
			}
			hash := s.blob("ink/batch", data)
			for _, row := range batch {
				var id string
				if err = json.Unmarshal(row["id"], &id); err != nil {
					return s, err
				}
				s.parts["ink/"+digest([]byte(id))] = hash
			}
		}
	}
	removeTransientBoardFields(board)
	board["schemaVersion"], _ = json.Marshal(SchemaVersion)
	return s, s.put("board/state", board)
}

type readBlob func(string, string) ([]byte, error)

func decode(parts map[string]string, read readBlob, extend func(string, document) error) ([]byte, error) {
	b, err := read("board/state", parts["board/state"])
	if err != nil {
		return nil, err
	}
	var board document
	if err = json.Unmarshal(b, &board); err != nil || board == nil {
		return nil, ErrInvalid
	}
	removeTransientBoardFields(board)
	delete(board, "schemaVersion")
	total := len(b)
	for _, g := range groups {
		records := []record{}
		inkFiles := map[string]map[string]document{}
		positions := map[string]int{}
		if h, ok := parts["orders/"+g.dir]; ok {
			b, e := read("orders/"+g.dir, h)
			if e != nil {
				return nil, e
			}
			ids, err := readRows[string](b, "ids")
			if err != nil || len(ids) > g.limit {
				return nil, ErrInvalid
			}
			for i, id := range ids {
				if _, dup := positions[id]; dup {
					return nil, ErrInvalid
				}
				positions[id] = i
			}
		}
		for key, hash := range parts {
			if !strings.HasPrefix(key, g.dir+"/") {
				continue
			}
			if g.dir == "ink" {
				batch, ok := inkFiles[hash]
				if !ok {
					raw, e := read(key, hash)
					if e != nil {
						return nil, e
					}
					total += len(raw)
					if total > DocumentLimit*2 {
						return nil, ErrInvalid
					}
					strokes, err := readRows[document](raw, "strokes")
					if err != nil || len(strokes) > maxInkBatch {
						return nil, ErrInvalid
					}
					batch = map[string]document{}
					for _, row := range strokes {
						var id string
						if json.Unmarshal(row["id"], &id) != nil || id == "" {
							return nil, ErrInvalid
						}
						key := "ink/" + digest([]byte(id))
						if _, dup := batch[key]; dup {
							return nil, ErrInvalid
						}
						batch[key] = row
					}
					inkFiles[hash] = batch
				}
				row, ok := batch[key]
				if !ok {
					return nil, ErrInvalid
				}
				if err := extend(key, row); err != nil {
					return nil, err
				}
				records = append(records, record{Value: row})
			} else {
				b, e := read(key, hash)
				if e != nil {
					return nil, e
				}
				total += len(b)
				if total > DocumentLimit*2 {
					return nil, ErrInvalid
				}
				var r record
				if e = json.Unmarshal(b, &r); e != nil || r.Value == nil {
					return nil, ErrInvalid
				}
				var id string
				if json.Unmarshal(r.Value["id"], &id) != nil || key != g.dir+"/"+digest([]byte(id)) {
					return nil, ErrInvalid
				}
				if g.dir == "cards" {
					if err := readCard(r.Value); err != nil {
						return nil, err
					}
					if err := extend(key, r.Value); err != nil {
						return nil, err
					}
				}
				if r.Body != "" {
					if g.dir != "cards" || !validHash(r.Body) {
						return nil, ErrInvalid
					}
					body, e := read("bodies/"+strings.TrimPrefix(key, "cards/"), r.Body)
					if e != nil {
						return nil, e
					}
					total += len(body)
					if total > 2*DocumentLimit || !utf8.Valid(body) {
						return nil, ErrInvalid
					}
					r.Value["text"], e = json.Marshal(string(body))
					if e != nil {
						return nil, e
					}
				}
				records = append(records, r)
			}
			if len(records) > g.limit {
				return nil, ErrInvalid
			}
		}
		if len(records) == 0 {
			continue
		}
		// Independent additions may be absent from the order list of the
		// other offline device. They follow that list in stable ID order.
		seen := make(map[string]bool, len(records))
		for i := range records {
			r := &records[i]
			if json.Unmarshal(r.Value["id"], &r.id) != nil || r.id == "" || seen[r.id] {
				return nil, ErrInvalid
			}
			seen[r.id] = true
			r.order = len(positions)
			if pos, ok := positions[r.id]; ok {
				r.order = pos
			}
		}
		slices.SortFunc(records, func(a, b record) int {
			if a.order != b.order {
				return a.order - b.order
			}
			return strings.Compare(a.id, b.id)
		})
		rows := make([]document, 0, len(records))
		for _, r := range records {
			rows = append(rows, r.Value)
		}
		board[g.field], err = json.Marshal(rows)
		if err != nil {
			return nil, err
		}
	}
	out, err := json.Marshal(board)
	if len(out) > DocumentLimit {
		return nil, ErrInvalid
	}
	return out, err
}

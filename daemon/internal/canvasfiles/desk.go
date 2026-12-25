package canvasfiles

import (
	"encoding/json"
	"strings"
)

// DeskPatch contains only changes authorized by the validated operation.
type DeskPatch struct {
	Fields  map[string][]string // card ID to edited wire fields
	Restore map[string]string   // record key to its verified pre-removal blob
}

func (v View) DeskRecord(kind, id string) (key, hash string) {
	if kind != "cards" && kind != "edges" {
		return "", ""
	}
	key = kind + "/" + digest([]byte(id))
	return key, v.parts[key]
}

// Desk decisions may move existing cards, add or remove cards and edges, and
// settle one receipt. Keep the rest of the verified revision in its disk form.
func preserveDeskParts(next snapshot, prior View, raw []byte, decisionID string, read readBlob, patches ...DeskPatch) error {
	if prior.Document == nil {
		return ErrIncomplete
	}
	type position struct {
		ID string  `json:"id"`
		X  float64 `json:"x"`
		Y  float64 `json:"y"`
	}
	var before, after struct {
		Version  json.RawMessage `json:"version"`
		Revision json.RawMessage `json:"revision"`
		Objects  []position      `json:"objects"`
	}
	if json.Unmarshal(prior.Document, &before) != nil || json.Unmarshal(raw, &after) != nil {
		return ErrInvalid
	}
	positions := make(map[string]position, len(before.Objects))
	for _, card := range before.Objects {
		positions["cards/"+digest([]byte(card.ID))] = card
	}
	receipt := "decisions/" + digest([]byte(decisionID))
	if _, ok := next.parts[receipt]; !ok {
		return ErrInvalid
	}
	var edits DeskPatch
	if len(patches) > 0 {
		edits = patches[0]
	}
	changed := map[string]string{}
	for id := range edits.Fields {
		key, _ := prior.DeskRecord("cards", id)
		changed[id] = next.parts[key]
	}
	for key, hash := range prior.parts {
		kind, _, _ := strings.Cut(key, "/")
		switch kind {
		case "plugins":
			next.parts[key] = hash
		case "cards", "edges":
			if _, kept := next.parts[key]; kept {
				next.parts[key] = hash
			}
		case "decisions":
			if key != receipt {
				next.parts[key] = hash
			}
		}
	}
	for _, card := range after.Objects {
		key := "cards/" + digest([]byte(card.ID))
		if original, exists := positions[key]; exists && original != card {
			x, _ := json.Marshal(card.X)
			y, _ := json.Marshal(card.Y)
			if err := patchDeskRecord(next, key, prior.parts[key], document{"x": x, "y": y}, read); err != nil {
				return err
			}
		}
	}
	for id, fields := range edits.Fields {
		key, old := prior.DeskRecord("cards", id)
		if old == "" && len(fields) > 0 {
			newSource := true
			for _, f := range fields {
				if f != "anchor_links" {
					newSource = false
				}
			}
			// New cards already carry links in their full record. On undo the
			// complete record can be gone, so no partial patch is necessary.
			if newSource {
				continue
			}
		}
		if old == "" {
			return ErrInvalid
		}
		if changed[id] == "" {
			continue
		}
		var projected, original document
		var newValue, oldValue document
		b, err := read(key, old)
		if err != nil {
			return err
		}
		if json.Unmarshal(b, &original) != nil || json.Unmarshal(original["value"], &oldValue) != nil ||
			json.Unmarshal(next.files[blobPath(key, changed[id])], &projected) != nil || json.Unmarshal(projected["value"], &newValue) != nil {
			return ErrInvalid
		}
		copyField := func(dst, src document, field string) {
			if v := src[field]; v != nil {
				dst[field] = v
			} else {
				delete(dst, field)
			}
		}
		for _, field := range fields {
			switch field {
			case "title":
				copyField(oldValue, newValue, "header_title")
			case "width":
				field = "w"
			case "height":
				field = "h"
			case "text":
				copyField(original, projected, "body")
				continue
			case "format", "sources", "layer", "x", "y", "anchor_links", "responses":
			default:
				return ErrInvalid
			}
			copyField(oldValue, newValue, field)
		}
		original["value"], err = json.Marshal(oldValue)
		if err != nil {
			return err
		}
		if err = next.put(key, original); err != nil {
			return err
		}
	}
	for key, hash := range edits.Restore {
		if !validKey(key) || (!strings.HasPrefix(key, "cards/") && !strings.HasPrefix(key, "edges/")) || !validHash(hash) || prior.parts[key] != "" || next.parts[key] == "" {
			return ErrInvalid
		}
		b, e := read(key, hash)
		if e != nil {
			return e
		}
		next.parts[key] = hash
		next.files[blobPath(key, hash)] = b
	}
	if hash := prior.parts[receipt]; hash != "" {
		var r record
		if err := json.Unmarshal(next.files[blobPath(receipt, next.parts[receipt])], &r); err != nil {
			return err
		}
		if err := patchDeskRecord(next, receipt, hash, document{"state": r.Value["state"], "retained": r.Value["retained"], "at": r.Value["at"]}, read); err != nil {
			return err
		}
	}

	// Existing record order is unchanged unless the decision adds or removes
	// an entity. Keep the exact previous order, including an absent index.
	orderChanged := map[string]bool{}
	for _, pair := range [][2]map[string]string{{prior.parts, next.parts}, {next.parts, prior.parts}} {
		for key := range pair[0] {
			if _, exists := pair[1][key]; !exists {
				kind, _, _ := strings.Cut(key, "/")
				orderChanged[kind] = true
			}
		}
	}
	for _, kind := range []string{"cards", "edges", "plugins", "decisions"} {
		if !orderChanged[kind] {
			key := "orders/" + kind
			if hash, ok := prior.parts[key]; ok {
				next.parts[key] = hash
			} else {
				delete(next.parts, key)
			}
		}
	}
	const board = "board/state"
	oldBoard, err := read(board, prior.parts[board])
	if err != nil {
		return err
	}
	var stored document
	if json.Unmarshal(oldBoard, &stored) != nil || stored == nil || after.Version == nil || after.Revision == nil {
		return ErrInvalid
	}
	removeTransientBoardFields(stored)
	stored["version"] = after.Version
	stored["revision"] = after.Revision
	if stored["schemaVersion"] == nil {
		stored["schemaVersion"], _ = json.Marshal(SchemaVersion)
	}
	return next.put(board, stored)
}

func patchDeskRecord(next snapshot, key, hash string, fields document, read readBlob) error {
	raw, err := read(key, hash)
	if err != nil {
		return err
	}
	var envelope, row document
	if json.Unmarshal(raw, &envelope) != nil || json.Unmarshal(envelope["value"], &row) != nil || row == nil {
		return ErrInvalid
	}
	for key, value := range fields {
		if value == nil {
			delete(row, key)
		} else {
			row[key] = value
		}
	}
	envelope["value"], err = json.Marshal(row)
	if err != nil {
		return err
	}
	if envelope["schemaVersion"] == nil {
		envelope["schemaVersion"], _ = json.Marshal(SchemaVersion)
	}
	return next.put(key, envelope)
}

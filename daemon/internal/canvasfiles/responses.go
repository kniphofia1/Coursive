package canvasfiles

import (
	"bytes"
	"encoding/json"
	"maps"
	"os"
	"slices"
)

// Each key keeps the revisions that actually edited it. Copying an existing
// answer into a later save must not give it a new clock or undo a deletion
// made by a peer. A third peer may still be working from before both edits.
type responseEdit struct {
	writer  string
	value   string
	present bool
}

type responseState map[string][]responseEdit

func chosenAnswer(edits []responseEdit, index map[string]revision) responseEdit {
	var best responseEdit
	for _, e := range edits {
		if best.writer == "" || index[e.writer].winsOver(index[best.writer]) {
			best = e
		}
	}
	return best
}

// Keep concurrent edits until every parent has been considered. A descendant
// always supersedes its own ancestors, even if its device clock is behind.
func addAnswer(edits []responseEdit, next responseEdit, index map[string]revision) []responseEdit {
	for _, prior := range edits {
		if prior.writer == next.writer || ancestor(index, next.writer, index[prior.writer]) {
			return edits
		}
	}
	kept := make([]responseEdit, 0, len(edits)+1)
	for _, prior := range edits {
		if !ancestor(index, prior.writer, index[next.writer]) {
			kept = append(kept, prior)
		}
	}
	return append(kept, next)
}

func joinAnswers(parents []string, states map[string]responseState, index map[string]revision) responseState {
	merged := responseState{}
	for _, p := range parents {
		for k, edits := range states[p] {
			if len(merged[k]) == 0 {
				merged[k] = edits
				continue
			}
			for _, e := range edits {
				merged[k] = addAnswer(merged[k], e, index)
			}
		}
	}
	return merged
}

func (state responseState) apply(id string, values map[string]string, index map[string]revision) {
	for k, edits := range state {
		if _, exists := values[k]; !exists && chosenAnswer(edits, index).present {
			state[k] = []responseEdit{{writer: id}}
		}
	}
	for k, value := range values {
		if prior := chosenAnswer(state[k], index); !prior.present || prior.value != value {
			state[k] = []responseEdit{{writer: id, value: value, present: true}}
		}
	}
}

// Stop at the latest card snapshot through which every path passes. Only
// replay descendants of that fork, in height order, without recursive reads.
func responseHistory(key string, ids []string, nodes []revision) []revision {
	pending := map[string]bool{}
	for _, id := range ids {
		pending[id] = true
	}
	var history []revision
	for _, n := range slices.Backward(nodes) {
		if !pending[n.id] {
			continue
		}
		delete(pending, n.id)
		history = append(history, n)
		if _, writes := n.Parts[key]; writes && len(pending) == 0 {
			slices.Reverse(history)
			return history
		}
		if len(n.Parents) == 0 {
			break
		}
		for _, p := range n.Parents {
			pending[p] = true
		}
	}
	return nil
}

// Keep the ordinary card winner's layout, text and unknown fields. Only
// combine answers while the question body and block definitions agree.
func projectResponses(root *os.Root, key string, winner []byte, ids []string, index map[string]revision, nodes []revision) ([]byte, error) {
	var card record
	if len(ids) < 2 || json.Unmarshal(winner, &card) != nil || card.Value == nil {
		return winner, nil
	}
	// Most parallel saves only move a card. If all tips agree, the current
	// answer is already correct and no historical payload is needed.
	remaining := DocumentLimit
	tips := map[string]map[string]string{}
	read := func(hash string) (map[string]string, error) {
		if hash == "" { // card deletion
			return nil, nil
		}
		if values, ok := tips[hash]; ok {
			return values, nil
		}
		raw, err := readVerifiedPart(root, key, hash)
		if err != nil {
			return nil, err
		}
		remaining -= len(raw)
		if remaining < 0 {
			return nil, ErrInvalid
		}
		var r record
		if json.Unmarshal(raw, &r) != nil || r.Body != card.Body || !bytes.Equal(r.Value["blocks"], card.Value["blocks"]) {
			return nil, nil
		}
		// The same SVG source can be rendered as HTML or a native diagram.
		// State belongs to that renderer as well as to the source text.
		if bytes.Equal(card.Value["type"], []byte(`"widget"`)) || bytes.Equal(r.Value["type"], []byte(`"widget"`)) {
			if !bytes.Equal(r.Value["type"], card.Value["type"]) || !bytes.Equal(r.Value["format"], card.Value["format"]) {
				return nil, nil
			}
		}
		values := map[string]string{}
		if v, ok := r.Value["responses"]; ok && json.Unmarshal(v, &values) != nil {
			return nil, nil
		}
		return values, nil
	}
	var first map[string]string
	agree := true
	for _, id := range ids {
		hash := index[id].Parts[key]
		values, err := read(hash)
		if err != nil || values == nil {
			return winner, err
		}
		tips[hash] = values
		if first == nil {
			first = values
		} else if !maps.Equal(first, values) {
			agree = false
		}
	}
	if agree {
		return winner, nil
	}
	history := responseHistory(key, ids, nodes)
	if len(history) == 0 {
		return winner, nil
	}
	answers, err := replayAnswers(key, history, ids, index, read)
	if err != nil || answers == nil {
		return winner, err
	}
	card.Value["responses"], _ = json.Marshal(answers)
	return json.Marshal(card)
}

func replayAnswers(key string, history []revision, ids []string, index map[string]revision, read func(string) (map[string]string, error)) (map[string]string, error) {
	uses := map[string]int{}
	for _, n := range history[1:] {
		for _, p := range n.Parents {
			uses[p]++
		}
	}
	states := map[string]responseState{}
	for i, n := range history {
		var state responseState
		switch {
		case i == 0:
			state = responseState{}
		case len(n.Parents) == 1:
			p := n.Parents[0]
			state = states[p]
			// Even an unrelated save may be the start of a new branch.
			if uses[p] > 1 {
				state = maps.Clone(state)
			}
		default:
			state = joinAnswers(n.Parents, states, index)
		}
		for _, p := range n.Parents {
			uses[p]--
			if uses[p] == 0 {
				delete(states, p)
			}
		}
		states[n.id] = state
		hash, writes := n.Parts[key]
		if !writes {
			continue
		}
		values, err := read(hash)
		if err != nil || values == nil {
			return nil, err
		}
		state.apply(n.id, values, index)
	}
	answers := map[string]string{}
	for k, edits := range joinAnswers(ids, states, index) {
		if e := chosenAnswer(edits, index); e.present {
			answers[k] = e.value
		}
	}
	return answers, nil
}

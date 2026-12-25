package pluginfabric

import (
	"bytes"
	"encoding/json"
	"errors"
	"regexp"
	"strings"
	"unicode/utf16"
)

const (
	DocumentParse  = "document.parse@1"
	SpeechSpeak    = "speech.speak@1"
	maxSafeInteger = 1<<53 - 1
)

var selectionID = regexp.MustCompile(`^[A-Za-z0-9_.:-]{1,256}$`)
var ErrSelection = errors.New("无效的选区")

// SelectionContext is a single selection, never a capability to read its source.
// ParseSelection checks the wire shape. The library must still verify the quote.
type SelectionContext struct {
	Kind     string      `json:"kind"`
	CardID   string      `json:"card_id"`
	Quote    string      `json:"quote"`
	Range    []int64     `json:"utf16_range,omitempty"`
	Page     int64       `json:"page,omitempty"`
	Rects    [][]float64 `json:"rects,omitempty"`
	MediaRef string      `json:"media_ref,omitempty"`
	StartMS  *int64      `json:"start_ms,omitempty"`
	EndMS    *int64      `json:"end_ms,omitempty"`
	Sentence string      `json:"sentence,omitempty"`
}

// JSON numbers such as 1.0 denote the same safe integer in all three hosts.
func decodeSelection(raw []byte, s *SelectionContext) error {
	type wire SelectionContext
	var v struct {
		*wire
		Range []*float64 `json:"utf16_range"`
		Page  *float64   `json:"page"`
		Start *float64   `json:"start_ms"`
		End   *float64   `json:"end_ms"`
	}
	v.wire = (*wire)(s)
	if err := json.Unmarshal(raw, &v); err != nil {
		return err
	}
	integer := func(n *float64) *int64 {
		if n == nil || *n < 0 || *n > maxSafeInteger || *n != float64(int64(*n)) {
			return nil
		}
		i := int64(*n)
		return &i
	}
	for _, n := range v.Range {
		i := integer(n)
		if i == nil {
			return ErrSelection
		}
		s.Range = append(s.Range, *i)
	}
	if i := integer(v.Page); i != nil {
		s.Page = *i
	}
	s.StartMS, s.EndMS = integer(v.Start), integer(v.End)
	return nil
}

func ParseSelection(raw []byte) (*SelectionContext, error) {
	var s SelectionContext
	var fields map[string]json.RawMessage
	if len(raw) > 256<<10 || decodeSelection(raw, &s) != nil || json.Unmarshal(raw, &fields) != nil ||
		!selectionID.MatchString(s.CardID) || strings.TrimSpace(s.Quote) == "" {
		return nil, ErrSelection
	}
	// JSON null silently decodes to zero in a numeric slice. Neither array may contain it.
	if bytes.Contains(fields["utf16_range"], []byte("null")) || bytes.Contains(fields["rects"], []byte("null")) {
		return nil, ErrSelection
	}
	units := int64(len(utf16.Encode([]rune(s.Quote))))
	if units > 8192 {
		return nil, ErrSelection
	}
	for _, key := range []string{"kind", "card_id", "quote"} {
		if fields[key] == nil {
			return nil, ErrSelection
		}
		delete(fields, key)
	}
	switch s.Kind {
	case "markdown", "pdf":
		if len(s.Range) != 2 || s.Range[0] < 0 || s.Range[1] > maxSafeInteger || s.Range[1]-s.Range[0] != units || fields["utf16_range"] == nil {
			return nil, ErrSelection
		}
		delete(fields, "utf16_range")
		if s.Kind == "pdf" {
			if s.Page < 1 || s.Page > maxSafeInteger || len(s.Rects) < 1 || len(s.Rects) > 1024 || fields["page"] == nil || fields["rects"] == nil {
				return nil, ErrSelection
			}
			for _, r := range s.Rects {
				if len(r) != 4 || r[0] < 0 || r[1] < 0 || r[2] <= 0 || r[3] <= 0 || r[0]+r[2] > 1 || r[1]+r[3] > 1 {
					return nil, ErrSelection
				}
			}
			delete(fields, "page")
			delete(fields, "rects")
		}
	case "subtitle":
		if !selectionID.MatchString(s.MediaRef) || s.StartMS == nil || s.EndMS == nil || *s.StartMS < 0 || *s.EndMS <= *s.StartMS || *s.EndMS > maxSafeInteger {
			return nil, ErrSelection
		}
		delete(fields, "media_ref")
		delete(fields, "start_ms")
		delete(fields, "end_ms")
		if fields["sentence"] != nil {
			if !strings.Contains(s.Sentence, s.Quote) || len(utf16.Encode([]rune(s.Sentence))) > 8192 {
				return nil, ErrSelection
			}
			delete(fields, "sentence")
		}
	default:
		return nil, ErrSelection
	}
	if len(fields) != 0 {
		return nil, ErrSelection
	}
	return &s, nil
}

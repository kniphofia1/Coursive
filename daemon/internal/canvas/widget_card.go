package canvas

import (
	"encoding/json"
	"io"
	"strings"
	"unicode/utf8"
)

const widgetSourceLimit = 256 << 10

func widgetFormat(format string) bool { return format == "html" || format == "svg" }

func validWidgetSource(format, text string) bool {
	return widgetFormat(format) && len(text) <= widgetSourceLimit && utf8.ValidString(text) && strings.TrimSpace(text) != ""
}

// One JSON object is the unit of response merging. Bound nesting as well as
// encoded bytes so every host can decode and copy it safely.
func validWidgetState(raw string) bool {
	var value map[string]any
	if len(raw) > 16<<10 || !utf8.ValidString(raw) || json.Unmarshal([]byte(raw), &value) != nil || value == nil {
		return false
	}
	return widgetDepth(value, 0)
}

func widgetDepth(value any, level int) bool {
	switch v := value.(type) {
	case map[string]any:
		if level >= 32 {
			return false
		}
		for _, child := range v {
			if !widgetDepth(child, level+1) {
				return false
			}
		}
	case []any:
		if level >= 32 {
			return false
		}
		for _, child := range v {
			if !widgetDepth(child, level+1) {
				return false
			}
		}
	}
	return true
}

func importWidget(card StudyObject, format string, src io.Reader) (StudyImport, error) {
	raw, err := io.ReadAll(io.LimitReader(src, widgetSourceLimit+1))
	if err != nil {
		return StudyImport{}, err
	}
	if len(raw) > widgetSourceLimit {
		return StudyImport{}, ErrStudyLimit
	}
	card.Type, card.Format, card.Text = "widget", format, string(raw)
	card.Path, card.Source = "", ""
	if !validWidgetSource(format, card.Text) {
		return StudyImport{}, ErrStudyInvalid
	}
	return StudyImport{Objects: []StudyObject{card}}, nil
}

package canvas

import (
	"strings"
	"unicode/utf8"

	"golang.org/x/net/html"
)

// The plan belongs to the proposal. Persisted widget sources and responses
// remain readable independently of the assistant contract.
type TeachingPlan struct {
	Bottleneck     string `json:"bottleneck"`
	Interaction    string `json:"interaction"`
	VisualMapping  string `json:"visual_mapping"`
	InitialExample string `json:"initial_example"`
}

func validateTeachingPlan(op DeskOperation) error {
	p := op.TeachingPlan
	if op.Op != "add_widget_card" {
		if p != nil {
			return ErrStudyInvalid
		}
		return nil
	}
	if p == nil {
		return ErrStudyInvalid
	}
	for _, value := range []string{p.Bottleneck, p.Interaction, p.VisualMapping, p.InitialExample} {
		if strings.TrimSpace(value) == "" || utf8.RuneCountInString(value) > 240 {
			return ErrStudyInvalid
		}
	}
	if !validWidgetSource(op.Format, op.Text) {
		return ErrStudyInvalid
	}
	if op.Format == "html" && blankTeachingForm(op.Text) {
		return ErrStudyInvalid
	}
	return nil
}

// Inspect real controls only. Script strings, placeholders and labels
// cannot supply the worked example that must be visible before interaction.
func blankTeachingForm(source string) bool {
	z := html.NewTokenizer(strings.NewReader(source))
	empty, seeded, textarea := false, false, false
	for {
		switch z.Next() {
		case html.ErrorToken:
			return empty && !seeded
		case html.TextToken:
			if textarea && strings.TrimSpace(string(z.Text())) != "" {
				seeded = true
			}
		case html.EndTagToken:
			if name, _ := z.TagName(); string(name) == "textarea" {
				textarea = false
			}
		case html.StartTagToken, html.SelfClosingTagToken:
			t := z.Token()
			switch t.Data {
			case "textarea":
				textarea, empty = true, true
			case "input":
				var kind, value string
				for _, a := range t.Attr {
					switch a.Key {
					case "type":
						kind = strings.ToLower(a.Val)
					case "value":
						value = strings.TrimSpace(a.Val)
					}
				}
				switch kind {
				case "", "text", "number", "range", "color":
					if value == "" {
						empty = true
					} else {
						seeded = true
					}
				}
			}
		}
	}
}

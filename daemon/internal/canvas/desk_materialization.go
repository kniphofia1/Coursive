package canvas

import (
	"slices"
	"strings"
	"unicode/utf8"
)

// Quiz layout runs before the practice blocks are materialized.
const QuizCardWidth, QuizCardHeight = 540, 480

func NormalizeDeskOperations(d *DeskDraft, version int) error {
	d.Materialization = version
	d.Operations = slices.Clone(d.Operations)
	for i := range d.Operations {
		op := &d.Operations[i]
		if op.RequestedWidth != nil || op.RequestedHeight != nil {
			if version < 2 || (op.Op != "add" && op.Op != "add_widget_card" && op.Op != "update" && op.Op != "upsert_term_card") || !validDeskDimension(op.RequestedWidth, 240, 1400) || !validDeskDimension(op.RequestedHeight, 120, 1800) {
				return ErrStudyInvalid
			}
		}
		switch op.Op {
		case "add", "upsert_term_card":
			if op.Path != "" || op.LectureID != "" || (op.Format != "" && op.Format != "text" && op.Format != "markdown") {
				return ErrStudyInvalid
			}
			if version == 0 {
				continue
			}
			if op.Format == "" {
				op.Format = "markdown"
			}
			if version >= 2 {
				op.Width, op.Height = 380, 260
				if op.Format == "markdown" && longReadingText(op.Text) {
					op.Width, op.Height = 600, 850
				}
				if op.RequestedWidth != nil {
					op.Width = *op.RequestedWidth
				}
				if op.RequestedHeight != nil {
					op.Height = *op.RequestedHeight
				}
				continue
			}
			op.Width, op.Height = 360, 180
			if op.Format == "markdown" {
				op.Width, op.Height = 480, 280
				if longDeskHandout(op.Text) {
					op.Width, op.Height = 560, 420
				}
			}
		case "add_widget_card":
			if version < 2 || op.Path != "" || op.LectureID != "" || op.QuizID != "" || !validWidgetSource(op.Format, op.Text) {
				return ErrStudyInvalid
			}
			op.Width, op.Height = 600, 420
			if op.RequestedWidth != nil {
				op.Width = *op.RequestedWidth
			}
			if op.RequestedHeight != nil {
				op.Height = *op.RequestedHeight
			}
		case "update":
			if op.Format != "" && op.Format != "text" && op.Format != "markdown" && !widgetFormat(op.Format) {
				return ErrStudyInvalid
			}
		case "add_quiz_card":
			if op.Layout != nil {
				op.Width, op.Height = QuizCardWidth, QuizCardHeight
			}
			if op.QuizID == "" || op.Path != "" || op.LectureID != "" || len(op.Verified) > 0 {
				return ErrStudyInvalid
			}
		case "add_material_card", "add_lecture_card":
			if version == 0 || op.Format != "" || len(op.Verified) > 0 || op.Text != "" || (op.Op == "add_material_card" && (op.Path == "" || op.MaterialSHA == "" || op.LectureID != "")) || (op.Op == "add_lecture_card" && (op.LectureID == "" || op.Path != "")) {
				return ErrStudyInvalid
			}
		default:
			if op.Format != "" || op.Path != "" || op.LectureID != "" || len(op.Verified) > 0 {
				return ErrStudyInvalid
			}
		}
	}
	return nil
}

func longReadingText(text string) bool {
	return utf8.RuneCountInString(text) > 300 || strings.Count(text, "\n") >= 5
}

func validDeskDimension(value *float64, low, high float64) bool {
	return value == nil || (*value >= low && *value <= high)
}

func richDeskDraft(d DeskDraft) bool {
	for _, op := range d.Operations {
		if len(op.Verified) > 0 || op.Op == "add_material_card" || op.Op == "add_lecture_card" || op.Op == "add_quiz_card" {
			return true
		}
	}
	return false
}

// Version one stores the resulting dimensions in every new note operation.
func longDeskHandout(text string) bool {
	if utf8.RuneCountInString(text) > 800 {
		return true
	}
	headers := 0
	var fence string
	for line := range strings.SplitSeq(text, "\n") {
		trim := strings.TrimLeft(line, " ")
		if len(line)-len(trim) > 3 {
			continue
		}
		if fence != "" {
			if strings.HasPrefix(trim, fence) && strings.Trim(strings.TrimSpace(trim), fence[:1]) == "" {
				fence = ""
			}
			continue
		}
		if strings.HasPrefix(trim, "```") || strings.HasPrefix(trim, "~~~") {
			fence = trim[:len(trim)-len(strings.TrimLeft(trim, trim[:1]))]
			continue
		}
		title := strings.TrimLeft(trim, "#")
		count := len(trim) - len(title)
		if count >= 1 && count <= 6 && (strings.HasPrefix(title, " ") || strings.HasPrefix(title, "\t")) {
			headers++
			if headers == 2 {
				return true
			}
		}
	}
	return false
}

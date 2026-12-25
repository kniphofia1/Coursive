package canvas

import (
	"strings"
	"testing"
)

func TestWidgetCardByteLimits(t *testing.T) {
	demo := StudyObject{Type: "widget", Format: "html", Text: strings.Repeat("界", 87381) + "a", Responses: map[string]string{"widget_state": `{"v":"` + strings.Repeat("a", 16376) + `"}`}}
	if err := validateStudyContent(demo); err != nil {
		t.Fatal(err)
	}
	for _, state := range []string{demo.Responses["widget_state"] + " ", "null", "[]", "{", "true", strings.Repeat("[", 1000) + strings.Repeat("]", 1000)} {
		demo.Responses["widget_state"] = state
		if validateStudyContent(demo) == nil {
			t.Fatal("accepted invalid or oversized widget state")
		}
	}
	demo.Responses = nil
	demo.Text += "a"
	if validateStudyContent(demo) == nil {
		t.Fatal("accepted oversized source")
	}
	demo.Text = " "
	if validateStudyContent(demo) == nil {
		t.Fatal("accepted empty source")
	}
	demo.Text = "<svg/>"
	demo.Format = "markdown"
	if validateStudyContent(demo) == nil {
		t.Fatal("accepted unknown format")
	}
}

func TestWidgetImportRemainsInertInShare(t *testing.T) {
	s := new(Service)
	for _, ext := range []string{"svg", "html"} {
		r, err := s.importStudyAssetAt(t.Context(), nil, "", "example."+ext, strings.NewReader("<"+ext+">private</"+ext+">"), false, nil)
		if err != nil || len(r.Objects) != 1 || r.Objects[0].Type != "widget" || r.Objects[0].Format != ext {
			t.Fatal(r, err)
		}
		r.Objects[0].Responses = map[string]string{"widget_state": `{"answer":2}`}
		doc, err := s.shareResults(t.Context(), nil, canvasRef{}, StudyDocument{Objects: r.Objects})
		if err != nil || len(doc.Objects) != 1 || doc.Objects[0].Type != "text" || doc.Objects[0].Text == "" || strings.Contains(doc.Objects[0].Text, "private") || len(doc.Objects[0].Responses) != 0 {
			t.Fatal(doc, err)
		}
	}
	for _, raw := range []string{string([]byte{0xff}), strings.Repeat("a", 256<<10+1)} {
		if _, err := s.importStudyAssetAt(t.Context(), nil, "", "example.html", strings.NewReader(raw), false, nil); err == nil {
			t.Fatal("accepted malformed widget")
		}
	}
}

package portable

import (
	"encoding/json"
	"os"
	"reflect"
	"strings"
	"testing"
)

func TestTeachingCases(t *testing.T) {
	var cases []struct {
		Name, Markdown, Plain, Portable, NoDeepLinks string
		Blocks                                       []teachingBlock
	}
	raw, err := os.ReadFile("../../../docs/specs/fixtures/ui-fabric/cases.json")
	if err != nil {
		t.Fatal(err)
	}
	if err = json.Unmarshal(raw, &cases); err != nil {
		t.Fatal(err)
	}
	if len(cases) < 25 {
		t.Fatal("missing cases")
	}
	for _, tc := range cases {
		t.Run(tc.Name, func(t *testing.T) {
			blocks := []teachingBlock{}
			mapTeaching(tc.Markdown, func(s string) string { return s }, func(b teachingBlock, _ string) string { blocks = append(blocks, b); return "" }, true)
			if !reflect.DeepEqual(blocks, tc.Blocks) {
				t.Errorf("got %#v want %#v", blocks, tc.Blocks)
			}
			plain := mapTeaching(tc.Markdown, func(s string) string { return s }, func(b teachingBlock, body string) string { return b.markdown(body, false) }, false)
			if plain != tc.Plain {
				t.Errorf("raw fallback got %q want %q", plain, tc.Plain)
			}
			for _, mode := range []struct {
				lecture string
				no      bool
				want    string
			}{{"L", false, tc.Portable}, {"L", true, tc.NoDeepLinks}} {
				c := Converter{NoDeepLinks: mode.no}
				if got := c.Markdown(tc.Markdown, Doc{LectureID: mode.lecture}); got != mode.want {
					t.Errorf("lecture %q, plain %v: got %q want %q", mode.lecture, mode.no, got, mode.want)
				}
			}
		})
	}
}

func TestTeachingBoundaries(t *testing.T) {
	c := Converter{}
	md := "```ui:steps\n1. [File](coursive://file/unavailable) | [Slide](coursive://slide/L/1)\n```"
	if got := c.Markdown(md, Doc{}); got != "1. **File**: Slide" {
		t.Fatal(got)
	}
	body := strings.Repeat("item\n", 64)
	if parseTeaching("steps", "", body, 1, false, true).Fallback || !parseTeaching("steps", "", body+"x", 1, false, true).Fallback {
		t.Fatal("an unfinished fence has exactly 64 complete lines before its next item")
	}
}

func TestFlowTarget(t *testing.T) {
	md := "```ui:flow\ndir: LR\nA[One] -> B[Two]: next\n```"
	c := Converter{Mermaid: true}
	if !strings.Contains(c.Markdown(md, Doc{}), "flowchart LR\nn0[One] -->|next| n1[Two]") {
		t.Fatal("diagram missing")
	}
	if strings.Contains(c.Markdown(strings.Replace(md, "One", "<tag>", 1), Doc{}), "mermaid") {
		t.Fatal("unsafe diagram")
	}
	c.NoDeepLinks = true
	if got := c.Markdown(md, Doc{}); got != "1. One → Two: next" {
		t.Fatal(got)
	}
}

func TestTeachingHeaderBytes(t *testing.T) {
	md := "~~~ui:steps title=\"" + strings.Repeat("🎓", 2048) + "\"\n1. Readable\n~~~"
	c := Converter{}
	if got := c.Markdown(md, Doc{}); got != "> 1. Readable" {
		t.Errorf("oversized header produced %d bytes instead of the fallback", len(got))
	}
}

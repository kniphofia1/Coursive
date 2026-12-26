package canvas

import (
	"reflect"
	"strings"
	"testing"
)

func TestMeasuredHandout(t *testing.T) {
	body := strings.Repeat("## 例题\n\n| 时间 | 条件 |\n|---|---|\n| 3 | 到达 |\n\n逐步代入。\n\n", 18)
	op := DeskOperation{Op: "add", ID: "a", Title: "题目", Text: body, SourceTokens: []string{"receipt"}}
	ops, err := LayoutHandout([]DeskOperation{op})
	if err != nil {
		t.Fatal(err)
	}
	again, err := LayoutHandout([]DeskOperation{op})
	if err != nil || !reflect.DeepEqual(ops, again) {
		t.Fatal("unstable retry")
	}
	var joined strings.Builder
	var ids []string
	var edges int
	for _, p := range ops {
		if p.Op == "connect" {
			if p.From != ids[edges] || p.To != ids[edges+1] {
				t.Fatal("broken chain")
			}
			edges++
			continue
		}
		if p.SourceTokens[0] != "receipt" || *p.RequestedHeight > 1440 || p.Layout.Mode != "flow" {
			t.Fatal(p)
		}
		ids = append(ids, p.ID)
		joined.WriteString(p.Text)
	}
	if joined.String() != body || edges != len(ids)-1 || edges < 1 {
		t.Fatalf("%d cards, %d edges", len(ids), edges)
	}
	for _, bad := range []string{" +-----+-----+", "┌────┐", strings.Repeat("长段落", 1800), "~~~\n" + strings.Repeat("W", 120) + "\n~~~"} {
		op.Text = bad
		if _, err = LayoutHandout([]DeskOperation{op}); err == nil {
			t.Fatal("accepted oversized or fragile block")
		}
	}
}

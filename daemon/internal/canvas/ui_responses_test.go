package canvas

import (
	"fmt"
	"strings"
	"testing"
)

func TestFabricStateAndExercisesHaveIndependentQuotas(t *testing.T) {
	key := "_ui.0123456789abcdef.steps"
	o := StudyObject{Type: "practice", Blocks: []StudyBlock{{Type: "exercise", Text: "problem"}}, Responses: map[string]string{key: "private"}}
	if StudyText(o) != "problem" {
		t.Fatal(StudyText(o))
	}
	for i := 1; i < 32; i++ {
		o.Blocks = append(o.Blocks, StudyBlock{Type: "exercise"})
	}
	for i := range 32 {
		o.Responses[fmt.Sprint(i)] = "answer"
	}
	for i := range 63 {
		o.Responses[fmt.Sprintf("_ui.%016x.pick0", i)] = strings.Repeat("x", 512)
	}
	if err := validateStudyContent(o); err != nil {
		t.Fatal(err)
	}
	if text := StudyText(o); strings.Contains(text, "_ui.") || strings.Contains(text, "private") || !strings.Contains(text, "31: answer") {
		t.Fatal("unexpected learning context")
	}
	o.Responses["_ui.0123456789abcdef.next"] = "1"
	if validateStudyContent(o) == nil {
		t.Fatal("accepted 65 widget values")
	}
	o.Blocks[1].Type = "paragraph"
	for k, v := range map[string]string{
		key: strings.Repeat("界", 171), "_ui.abc.value": "1", "_ui.0123456789abcdef.bad.name": "1",
		"_ui.0123456789abcdef." + strings.Repeat("x", 33): "", "1": "1", "32": "0", "-1": "x", "0": strings.Repeat("a", 16001),
	} {
		o.Responses = map[string]string{k: v}
		if validateStudyContent(o) == nil {
			t.Errorf("invalid key or size accepted: %s", k)
		}
	}
}

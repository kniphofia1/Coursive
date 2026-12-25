package canvasfiles

import (
	"bytes"
	"strings"
	"testing"
)

func TestCanvasCausalOlderClientRetainsV5Extensions(t *testing.T) {
	a, b := openTestStore(t), openTestStore(t)
	const legacy = `{"version":1,"layers":[],"objects":[{"id":"movie","type":"video","x":1}],"strokes":[{"id":"i","tool":"pen","points":[[3,4,0.35]],"brush":{"family":"pen"}}]}`
	enhanced := strings.NewReplacer(`"x":1`, `"x":1,"media_ref":{"kind":"local"},"transcript":{"cues":[]}`, `"family":"pen"`, `"family":"pen","taper_start":0.25,"taper_end":0.5,"velocity_pressure":0.7`).Replace(legacy)
	moved := strings.NewReplacer(`"x":1`, `"x":5`, `[3,4`, `[7,4`)
	initial := saveTestStore(t, a, View{}, legacy)
	transfer(t, a, b, "")
	if _, err := SaveRevision(a, initial, []byte(enhanced), 1); err != nil {
		t.Fatal(err)
	}
	if _, err := SaveRevision(b, initial, []byte(moved.Replace(legacy)), 2); err != nil {
		t.Fatal(err)
	}
	transfer(t, a, b, "")
	got, err := ReadAt(b, "")
	if err != nil {
		t.Fatal(err)
	}
	equalDocument(t, got.Document, []byte(moved.Replace(enhanced)))
	v := saveTestStore(t, b, got, legacy)
	equalDocument(t, v.Document, []byte(enhanced))
	v = saveTestStore(t, b, v, strings.Replace(legacy, `"x":1`, `"x":2,"media_ref":null`, 1))
	if bytes.Contains(v.Document, []byte("transcript")) {
		t.Fatal("removed media retained transcript")
	}
}

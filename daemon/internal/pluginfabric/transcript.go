package pluginfabric

import (
	"regexp"
	"strings"
	"unicode/utf16"
)

type Cue struct {
	Start int64  `json:"start_ms"`
	End   int64  `json:"end_ms"`
	Text  string `json:"text"`
}

// Transcript is the durable part of a source import. Never persist the
// pasted link, expiring stream addresses, headers or filesystem paths.
type Transcript struct {
	Provider    string `json:"provider"`
	MediaRef    string `json:"media_ref"`
	Cues        []Cue  `json:"cues"`
	VideoDigest string `json:"video_sha256,omitempty"`
}

var sourceID = regexp.MustCompile(`^[a-z][a-z0-9-]{1,31}/[a-z][a-z0-9-]{1,31}$`)
var videoDigest = regexp.MustCompile(`^[a-f0-9]{64}$`)

func ValidMediaRef(id string) bool { return selectionID.MatchString(id) }

func (t Transcript) Valid() bool {
	if (t.Provider != "" && !sourceID.MatchString(t.Provider)) || (t.Provider == "" && t.VideoDigest != "") || !ValidMediaRef(t.MediaRef) || (t.VideoDigest != "" && !videoDigest.MatchString(t.VideoDigest)) || len(t.Cues) == 0 || len(t.Cues) > 10000 {
		return false
	}
	var start int64
	size := 0
	for _, c := range t.Cues {
		size += len(c.Text) + 1
		if c.Start < start || c.End <= c.Start || c.End > 7*24*3600000 || size > 780000 || strings.TrimSpace(c.Text) == "" || len(utf16.Encode([]rune(c.Text))) > 8192 {
			return false
		}
		start = c.Start
	}
	return true
}

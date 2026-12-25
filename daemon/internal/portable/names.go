package portable

import (
	"fmt"
	"regexp"
	"strings"
	"time"
	"unicode/utf8"
)

var badChars = regexp.MustCompile(`[\\/:*?"<>|\x00-\x1f]`)
var whitespace = regexp.MustCompile(`\s+`)

// Sanitize keeps CJK text readable while making it a safe path component.
func Sanitize(s, fallback string) string {
	s = badChars.ReplaceAllString(strings.TrimSpace(s), "_")
	s = strings.Trim(whitespace.ReplaceAllString(s, " "), " ._")
	for utf8.RuneCountInString(s) > 80 {
		r := []rune(s)
		s = strings.TrimRight(string(r[:80]), " ._")
	}
	if s == "" {
		return fallback
	}
	return s
}

func UnixISO(t int64) string {
	if t <= 0 {
		return ""
	}
	return time.Unix(t, 0).Format(time.RFC3339)
}

func Clock(ms int64) string {
	s := ms / 1000
	if s >= 3600 {
		return fmt.Sprintf("%d:%02d:%02d", s/3600, s%3600/60, s%60)
	}
	return fmt.Sprintf("%02d:%02d", s/60, s%60)
}

func InvalidName(s string) bool { return badChars.MatchString(s) }

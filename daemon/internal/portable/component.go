package portable

import (
	"path"
	"strings"
	"unicode"
	"unicode/utf8"

	"golang.org/x/text/unicode/norm"
)

func ReservedName(name string) bool {
	base, _, _ := strings.Cut(name, ".")
	base = strings.ToUpper(strings.TrimRight(base, " "))
	switch base {
	case "CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$":
		return true
	}
	if strings.HasPrefix(base, "COM") || strings.HasPrefix(base, "LPT") {
		n := base[3:]
		return utf8.RuneCountInString(n) == 1 && strings.Contains("123456789¹²³", n)
	}
	return false
}

// ValidComponent checks a complete filesystem segment, including imported
// names. Callers separately enforce NFC and their own hidden-file policy.
func ValidComponent(s string) bool {
	return s != "" && len(s) <= 255 && utf8.ValidString(s) &&
		strings.TrimRight(s, " .") == s && !ReservedName(s) && !strings.ContainsAny(s, `\/:*?"<>|`) &&
		strings.IndexFunc(s, unicode.IsControl) < 0
}

// Filename keeps the extension intact when shortening a long material name.
func Filename(name string) string {
	name = cleanComponent(path.Base(name))
	ext := path.Ext(name)
	if ReservedName(name) {
		name = "_" + name
	}
	if len(ext) > 1 && len(ext) <= 24 && (len(name) > 200 || utf8.RuneCountInString(name) > 160) {
		stem := Component(strings.TrimSuffix(name, ext), "asset", 160-utf8.RuneCountInString(ext), 200-len(ext))
		return stem + ext
	}
	return Component(name, "asset", 160, 200)
}

func cleanComponent(value string) string {
	clean := strings.Map(func(r rune) rune {
		if unicode.IsControl(r) || strings.ContainsRune(`<>:"/\|?*`, r) {
			return -1
		}
		return r
	}, strings.ToValidUTF8(value, ""))
	clean = norm.NFC.String(strings.Join(strings.Fields(clean), " "))
	return strings.Trim(clean, " .")
}

// Component returns a single canonical segment. Escape a device name even
// if it only becomes one after truncation (for example CON.longname).
func Component(value, fallback string, runes, bytes int) string {
	clean := cleanComponent(value)
	var b strings.Builder
	for _, r := range clean {
		if runes <= 0 || b.Len()+utf8.RuneLen(r) > bytes {
			break
		}
		b.WriteRune(r)
		runes--
	}
	result := strings.TrimRight(b.String(), " .")
	if result == "" {
		return fallback
	}
	if ReservedName(result) {
		return Component("_"+result, fallback, utf8.RuneCountInString(result)+runes, bytes)
	}
	return result
}

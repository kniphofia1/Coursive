package spaces

import (
	"strings"
	"testing"
	"unicode/utf8"
)

func TestDirectoryKeyPortable(t *testing.T) {
	f := Format{Version: Version, LibraryID: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}
	s := f.NewSpace("personal", "个人空间")
	if s.Key != "个人空间-0f32fd943036" {
		t.Fatal(s.Key)
	}
	for raw, want := range map[string]string{
		"  e\u0301   课堂 <>:\"/\\|?*\x00. ": "é 课堂",
		"  .\x03<>":                        "canvas", "CON": "_CON", "Prn.txt": "_Prn.txt", "LPT9": "_LPT9",
		"COM¹.pdf": "_COM¹.pdf", "NUL .x": "_NUL .x", "AUX": "_AUX",
		strings.Repeat("课", 60): strings.Repeat("课", 24), strings.Repeat("a", 60): strings.Repeat("a", 32),
	} {
		k := f.NewCanvas(s, "test-board", raw).Key
		if k != want+"-22d5b7482c56" || !IsDirectoryKey(k) || !utf8.ValidString(k) {
			t.Fatalf("%q => %q", raw, k)
		}
	}
	for _, bad := range []string{s.ID, "a/xx-22d5b7482c56", "e\u0301-22d5b7482c56", "CON-22d5b7482c56", "a-22d5B7482c56", "a-zzzzzzzzzzzz", "x.-22d5b7482c56"} {
		if IsDirectoryKey(bad) {
			t.Fatalf("accepted %q", bad)
		}
	}
}

func TestMaterialPaths(t *testing.T) {
	p := NewMaterialPaths(Space{})
	a, b := strings.Repeat("a", 64), strings.Repeat("b", 64)
	if p.Allocate("", "课件.pdf", a) != "materials/课件.pdf" || p.Allocate("", "课件.PDF", a) != "materials/课件.pdf" || p.Allocate("", "课件.pdf", b) != "materials/课件-bbbbbbbbbbbb.pdf" {
		t.Fatal(p)
	}
	if p.Allocate("", "é.pdf", a) != p.Allocate("", "e\u0301.pdf", a) {
		t.Fatal(p)
	}
}

func TestPortableMaterialNames(t *testing.T) {
	p := NewMaterialPaths(Space{})
	h := strings.Repeat("c", 64)
	for _, name := range []string{strings.Repeat("a", 158) + ".pdf", strings.Repeat("材", 66) + ".pdf", strings.Repeat("b", 140) + ".扫描清晰版.pdf"} {
		rel := p.Allocate("", name, h)
		if !validMaterialPath(rel) || !strings.HasSuffix(rel, ".pdf") {
			t.Errorf("lost extension: %q", rel)
		}
	}
	for _, bad := range []string{"NUL .pdf", "LPT².txt", "data\u0085.pdf", "data\u007f.pdf", "COM1", "a. ", ".tmp"} {
		if validMaterialPath("materials/" + bad) {
			t.Errorf("accepted %q", bad)
		}
	}
}

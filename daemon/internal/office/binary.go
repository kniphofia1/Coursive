package office

import (
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"os"
	"strings"
	"unicode/utf16"

	"github.com/richardlehane/mscfb"
)

var little = binary.LittleEndian

func readBinary(ctx context.Context, source *os.File, ext string, out *strings.Builder) error {
	wanted := map[string][]byte{"worddocument": nil, "0table": nil, "1table": nil}
	if ext == ".ppt" {
		wanted = map[string][]byte{"powerpoint document": nil, "current user": nil}
	}
	if err := readCompound(ctx, source, wanted); err != nil {
		return err
	}
	if ext == ".doc" {
		return readWord97(wanted, out)
	}
	return readPowerPoint97(ctx, wanted["powerpoint document"], wanted["current user"], out)
}
func readCompound(ctx context.Context, source io.ReaderAt, wanted map[string][]byte) error {
	r, err := mscfb.New(source)
	if err != nil {
		return fmt.Errorf("%w: %v", ErrInvalid, err)
	}
	for {
		if err := ctx.Err(); err != nil {
			return err
		}
		entry, err := r.Next()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return fmt.Errorf("%w: %v", ErrInvalid, err)
		}
		key := strings.ToLower(entry.Name)
		if data, needed := wanted[key]; needed && data == nil && len(entry.Path) == 0 {
			if entry.Size < 0 || entry.Size > streamLimit {
				return ErrInvalid
			}
			data := make([]byte, entry.Size)
			if _, err := io.ReadFull(r, data); err != nil {
				return fmt.Errorf("%w: %v", ErrInvalid, err)
			}
			wanted[key] = data
		}
	}
	return nil
}

func utf16Text(data []byte) string {
	units := make([]uint16, len(data)/2)
	for i := range units {
		units[i] = little.Uint16(data[2*i:])
	}
	return string(utf16.Decode(units))
}

func normalizeControls(s string) string {
	return strings.Map(func(r rune) rune {
		switch r {
		case '\r', '\v':
			return '\n'
		case 7:
			return '\t'
		case '\n', '\t', '\f':
			return r
		default:
			if r < 32 {
				return -1
			}
			return r
		}
	}, s)
}

func readWord97(streams map[string][]byte, out *strings.Builder) error {
	word := streams["worddocument"]
	// FibBase followed by FibRgW, FibRgLw, and FibRgFcLcb. MS-DOC
	// FibRgFcLcb97 field 33 points at the CLX piece table.
	if len(word) < 154 || little.Uint16(word) != 0xa5ec || little.Uint16(word[2:]) < 0xc1 {
		return ErrInvalid
	}
	flags := little.Uint16(word[10:])
	if flags&0x8100 != 0 {
		return ErrInvalid
	}
	table := streams["0table"]
	if flags&0x200 != 0 {
		table = streams["1table"]
	}
	words := int(little.Uint16(word[32:]))
	pos := 34 + words*2
	if pos+2 > len(word) {
		return ErrInvalid
	}
	longs := int(little.Uint16(word[pos:]))
	pos += 2
	fc := pos + longs*4
	if longs < 4 || fc+2+34*8 > len(word) || little.Uint16(word[fc:]) < 34 {
		return ErrInvalid
	}
	mainChars := int(little.Uint32(word[pos+3*4:]))
	clx := fc + 2 + 33*8
	start, size := int(little.Uint32(word[clx:])), int(little.Uint32(word[clx+4:]))
	if start < 0 || size < 0 || start > len(table) || size > len(table)-start {
		return ErrInvalid
	}
	data := table[start : start+size]
	for len(data) >= 3 && data[0] == 1 {
		n := int(little.Uint16(data[1:])) + 3
		if n > len(data) {
			return ErrInvalid
		}
		data = data[n:]
	}
	if len(data) < 9 || data[0] != 2 {
		return ErrInvalid
	}
	n := int(little.Uint32(data[1:]))
	if n < 4 || n > len(data)-5 || (n-4)%12 != 0 {
		return ErrInvalid
	}
	pieces := data[5 : 5+n]
	count := (n - 4) / 12
	if int(little.Uint32(pieces[4*count:])) < mainChars {
		return ErrInvalid
	}
	for i := 0; i < count && out.Len() < MaxText; i++ {
		first := int(little.Uint32(pieces[4*i:]))
		last := int(little.Uint32(pieces[4*i+4:]))
		if first < 0 || last < first {
			return ErrInvalid
		}
		if first >= mainChars {
			break
		}
		chars := min(last, mainChars) - first
		offset := little.Uint32(pieces[4*(count+1)+8*i+2:])
		compressed := offset&0x40000000 != 0
		at := int(offset & 0x3fffffff)
		width := 2
		if compressed {
			at /= 2
			width = 1
		}
		if at > len(word) || chars > (len(word)-at)/width {
			return ErrInvalid
		}
		// Read just enough characters to fill the output budget.
		chars = min(chars, MaxText-out.Len()+1)
		raw := word[at : at+chars*width]
		if compressed {
			var decoded strings.Builder
			for _, b := range raw {
				r := rune(b)
				if b >= 0x80 && b < 0xa0 {
					r = wordCompressed[b-0x80]
				}
				decoded.WriteRune(r)
			}
			appendText(out, normalizeControls(decoded.String()))
		} else {
			appendText(out, normalizeControls(utf16Text(raw)))
		}
	}
	return nil
}

// MS-DOC FcCompressed mapping for the exception bytes.
var wordCompressed = [...]rune{
	'€', 0x81, '‚', 'ƒ', '„', '…', '†', '‡', 'ˆ', '‰', 'Š', '‹', 'Œ', 0x8d, 'Ž', 0x8f,
	0x90, '‘', '’', '“', '”', '•', '–', '—', '˜', '™', 'š', '›', 'œ', 0x9d, 'ž', 'Ÿ',
}

type pptRecord struct {
	kind      uint16
	instance  uint16
	container bool
	body      []byte
}

func pptAt(data []byte, pos int) (pptRecord, int, error) {
	if pos < 0 || pos > len(data)-8 {
		return pptRecord{}, 0, ErrInvalid
	}
	raw := data[pos:]
	n := int(little.Uint32(raw[4:]))
	if n < 0 || n > len(raw)-8 {
		return pptRecord{}, 0, ErrInvalid
	}
	v := little.Uint16(raw)
	return pptRecord{little.Uint16(raw[2:]), v >> 4, v&15 == 15, raw[8 : 8+n]}, pos + 8 + n, nil
}

func readPowerPoint97(ctx context.Context, data, user []byte, out *strings.Builder) error {
	return currentPowerPoint(ctx, data, user, func(document pptRecord, offsets map[uint32]int) error {
		for pos := 0; pos < len(document.body); {
			record, next, err := pptAt(document.body, pos)
			if err != nil {
				return err
			}
			pos = next
			if record.kind == 4080 && record.instance == 0 {
				return readSlides(ctx, data, record.body, offsets, out)
			}
		}
		return nil
	})
}
func currentPowerPoint(ctx context.Context, data, user []byte, visit func(pptRecord, map[uint32]int) error) error {
	current, _, err := pptAt(user, 0)
	if err != nil || current.kind != 4086 || len(current.body) < 12 || little.Uint32(current.body[4:]) != 0xe391c05f {
		return ErrInvalid
	}
	edit := int(little.Uint32(current.body[8:]))
	offsets := make(map[uint32]int)
	var documentID uint32
	for i := 0; ; i++ {
		if i >= 10000 {
			return ErrInvalid
		}
		if err := ctx.Err(); err != nil {
			return err
		}
		revision, _, err := pptAt(data, edit)
		if err != nil || revision.kind != 4085 || len(revision.body) < 28 {
			return ErrInvalid
		}
		if i == 0 {
			documentID = little.Uint32(revision.body[16:])
		}
		dir, _, err := pptAt(data, int(little.Uint32(revision.body[12:])))
		if err != nil || dir.kind != 6002 && dir.kind != 6001 {
			return ErrInvalid
		}
		buf := dir.body
		for len(buf) >= 4 {
			entry := little.Uint32(buf)
			id, count := entry&0xfffff, int(entry>>20)
			buf = buf[4:]
			if count == 0 || count > len(buf)/4 {
				return ErrInvalid
			}
			for j := range count {
				key := id + uint32(j)
				if _, ok := offsets[key]; !ok {
					offsets[key] = int(little.Uint32(buf[j*4:]))
				}
			}
			buf = buf[count*4:]
		}
		if len(buf) != 0 {
			return ErrInvalid
		}
		previous := int(little.Uint32(revision.body[8:]))
		if previous == 0 {
			break
		}
		if previous >= edit {
			return ErrInvalid
		}
		edit = previous
	}
	offset, ok := offsets[documentID]
	document, _, err := pptAt(data, offset)
	if !ok || err != nil || document.kind != 1000 {
		return ErrInvalid
	}
	return visit(document, offsets)
}

func readSlides(ctx context.Context, data, list []byte, offsets map[uint32]int, out *strings.Builder) error {
	page := 0
	for pos := 0; pos < len(list) && out.Len() < MaxText; {
		if err := ctx.Err(); err != nil {
			return err
		}
		record, next, err := pptAt(list, pos)
		if err != nil {
			return err
		}
		pos = next
		if record.kind != 1011 {
			writePPTText(record, out)
			continue
		}
		if len(record.body) < 4 {
			return ErrInvalid
		}
		offset, ok := offsets[little.Uint32(record.body)]
		slide, _, err := pptAt(data, offset)
		if !ok || err != nil || slide.kind != 1006 {
			return ErrInvalid
		}
		page++
		appendText(out, fmt.Sprintf("\n\n### 第 %d 页\n\n", page))
		if err := walkSlide(slide.body, out, 0); err != nil {
			return err
		}
	}
	return nil
}

func walkSlide(data []byte, out *strings.Builder, depth int) error {
	if depth > 48 {
		return ErrInvalid
	}
	for pos := 0; pos < len(data) && out.Len() < MaxText; {
		rec, next, err := pptAt(data, pos)
		if err != nil {
			return err
		}
		pos = next
		if rec.container || rec.kind == 0xf00d { // OfficeArtClientTextbox
			if err := walkSlide(rec.body, out, depth+1); err != nil {
				return err
			}
		} else {
			writePPTText(rec, out)
		}
	}
	return nil
}

func writePPTText(rec pptRecord, out *strings.Builder) {
	remaining := MaxText - out.Len()
	if remaining <= 0 {
		return
	}
	var text string
	switch rec.kind {
	case 4000:
		text = utf16Text(rec.body[:min(len(rec.body), 2*(remaining+1))])
	case 4008:
		var decoded strings.Builder
		for _, b := range rec.body[:min(len(rec.body), remaining)] {
			decoded.WriteRune(rune(b))
		}
		text = decoded.String()
	default:
		return
	}
	appendText(out, normalizeControls(text)+"\n")
}

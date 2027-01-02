package office

import (
	"bytes"
	"context"
	"encoding/xml"
	"errors"
	"io"
	"path"
	"strings"
)

const (
	slideXMLLimit = 8 << 20
	// A picture over its limit is left out, so it cannot hide the rest of the slide.
	maxImageBytes      = 16 << 20
	maxSlideImageBytes = 32 << 20
)

type SlideShape struct {
	X, Y, W, H float64
	Text       string
	Image      []byte
}
type SlidePage struct {
	Count         int
	Width, Height float64
	Title         string
	Shapes        []SlideShape
}
type slidePoint struct {
	X float64 `xml:"x,attr"`
	Y float64 `xml:"y,attr"`
}
type slideSize struct {
	W float64 `xml:"cx,attr"`
	H float64 `xml:"cy,attr"`
}
type slideItem struct {
	Offset      slidePoint `xml:"spPr>xfrm>off"`
	Size        slideSize  `xml:"spPr>xfrm>ext"`
	Placeholder struct {
		Type  string `xml:"type,attr"`
		Index string `xml:"idx,attr"`
	} `xml:"nvSpPr>nvPr>ph"`
	Paras []struct {
		Runs []struct {
			Text string `xml:"t"`
		} `xml:"r"`
	} `xml:"txBody>p"`
	Blip struct {
		ID string `xml:"http://schemas.openxmlformats.org/officeDocument/2006/relationships embed,attr"`
	} `xml:"blipFill>blip"`
}
type slideRelation struct {
	ID     string `xml:"Id,attr"`
	Kind   string `xml:"Type,attr"`
	Target string `xml:"Target,attr"`
	Mode   string `xml:"TargetMode,attr"`
}

type slideDeck struct {
	*officePackage
	relations map[string]map[string]slideRelation
	templates map[string]slideLayout
}

func newSlideDeck(pkg *officePackage) *slideDeck {
	return &slideDeck{
		officePackage: pkg,
		relations:     make(map[string]map[string]slideRelation),
		templates:     make(map[string]slideLayout),
	}
}

func (d *slideDeck) relationships(part string) (map[string]slideRelation, error) {
	if rels, ok := d.relations[part]; ok {
		return rels, nil
	}
	p := path.Join(path.Dir(part), "_rels", path.Base(part)+".rels")
	if d.entries[p] == nil {
		return nil, nil
	}
	result := map[string]slideRelation{}
	var list struct {
		Items []slideRelation `xml:"Relationship"`
	}
	if e := d.withXML(p, slideXMLLimit, func(d *xml.Decoder) error { return d.Decode(&list) }); e != nil {
		return nil, e
	}
	for _, rel := range list.Items {
		if rel.Mode == "External" {
			continue
		}
		if strings.HasPrefix(rel.Target, "/") {
			rel.Target = path.Clean(strings.TrimPrefix(rel.Target, "/"))
		} else {
			rel.Target = path.Join(path.Dir(part), rel.Target)
		}
		if strings.HasPrefix(rel.Target, "ppt/") {
			result[rel.ID] = rel
		}
	}
	d.relations[part] = result
	return result, nil
}

func (d *slideDeck) slideItems(ctx context.Context, name string) ([]slideItem, error) {
	var items []slideItem
	e := d.withXML(name, slideXMLLimit, func(d *xml.Decoder) error {
		for {
			if e := ctx.Err(); e != nil {
				return e
			}
			t, e := d.Token()
			if errors.Is(e, io.EOF) {
				return nil
			}
			if e != nil {
				return e
			}
			start, ok := t.(xml.StartElement)
			if !ok || (start.Name.Local != "sp" && start.Name.Local != "pic") {
				continue
			}
			if len(items) >= 2048 {
				return ErrInvalid
			}
			var item slideItem
			if e = d.DecodeElement(&item, &start); e != nil {
				return e
			}
			items = append(items, item)
		}
	})
	return items, e
}

// ReadSlidePage follows presentation order and layout placeholder geometry.
// Only package parts are opened. External relationships and active content
// have no role in rendering a page.
func ReadSlidePage(ctx context.Context, file io.ReaderAt, size int64, page int) (SlidePage, error) {
	read, err := openSlides(ctx, file, size)
	if err != nil {
		return SlidePage{}, err
	}
	return read(page)
}

type slideReader func(int) (SlidePage, error)

func openSlides(ctx context.Context, file io.ReaderAt, size int64) (slideReader, error) {
	pkg, e := openPackage(file, size)
	if e != nil {
		return nil, e
	}
	deck := newSlideDeck(pkg)
	pres := "ppt/presentation.xml"
	var doc struct {
		IDs []struct {
			ID     string `xml:"http://schemas.openxmlformats.org/officeDocument/2006/relationships id,attr"`
			Strict string `xml:"http://purl.oclc.org/ooxml/officeDocument/relationships id,attr"`
		} `xml:"sldIdLst>sldId"`
		Size slideSize `xml:"sldSz"`
	}
	if e = deck.withXML(pres, slideXMLLimit, func(d *xml.Decoder) error { return d.Decode(&doc) }); e != nil {
		return nil, e
	}
	if len(doc.IDs) == 0 || len(doc.IDs) > maxPages || !(doc.Size.W > 0 && doc.Size.H > 0) {
		return nil, ErrInvalid
	}
	rels, e := deck.relationships(pres)
	if e != nil {
		return nil, e
	}
	return func(page int) (SlidePage, error) {
		out := SlidePage{Width: doc.Size.W, Height: doc.Size.H, Count: len(doc.IDs)}
		if page < 1 || page > out.Count {
			return out, ErrInvalid
		}
		id := doc.IDs[page-1].ID
		if id == "" {
			id = doc.IDs[page-1].Strict
		}
		slide := rels[id]
		if !strings.HasSuffix(slide.Kind, "/slide") {
			return out, ErrInvalid
		}
		return deck.readSlide(ctx, slide.Target, out)
	}, nil
}

// Keep only shared placeholder geometry. Slide text and images are released
// after rendering each page.
type slideFrame struct {
	offset slidePoint
	size   slideSize
}

type slideLayout map[string]slideFrame

func (l slideLayout) frame(i slideItem) slideFrame {
	key := i.Placeholder
	if f, ok := l[key.Index+"|"+key.Type]; ok {
		return f
	}
	return l[key.Index]
}

func (d *slideDeck) layout(ctx context.Context, rels map[string]slideRelation, kind string) (slideLayout, error) {
	var target string
	for _, rel := range rels {
		if strings.HasSuffix(rel.Kind, kind) {
			if target != "" {
				return nil, ErrInvalid
			}
			target = rel.Target
		}
	}
	if target == "" || d.templates[target] != nil {
		return d.templates[target], nil
	}
	var master slideLayout
	if kind == "/slideLayout" {
		children, err := d.relationships(target)
		if err != nil {
			return nil, err
		}
		master, err = d.layout(ctx, children, "/slideMaster")
		if err != nil {
			return nil, err
		}
	}
	items, err := d.slideItems(ctx, target)
	if err != nil {
		return nil, err
	}
	layout := slideLayout{}
	for _, i := range items {
		f := slideFrame{i.Offset, i.Size}
		if f.size.W == 0 && master != nil {
			f = master.frame(i)
		}
		layout[i.Placeholder.Index+"|"+i.Placeholder.Type] = f
		layout[i.Placeholder.Index] = f
	}
	d.templates[target] = layout
	return layout, nil
}

func (d *slideDeck) readSlide(ctx context.Context, target string, out SlidePage) (SlidePage, error) {
	children, e := d.relationships(target)
	if e != nil {
		return out, e
	}
	layout, e := d.layout(ctx, children, "/slideLayout")
	if e != nil {
		return out, e
	}
	items, e := d.slideItems(ctx, target)
	if e != nil {
		return out, e
	}
	var textBytes int
	var imageBytes uint64
	for _, i := range items {
		if i.Size.W == 0 {
			frame := layout.frame(i)
			i.Size, i.Offset = frame.size, frame.offset
		}
		shape := SlideShape{X: i.Offset.X / out.Width, Y: i.Offset.Y / out.Height, W: i.Size.W / out.Width, H: i.Size.H / out.Height}
		var content strings.Builder
		for _, p := range i.Paras {
			if content.Len() > 0 {
				content.WriteByte('\n')
			}
			for _, r := range p.Runs {
				appendText(&content, r.Text)
			}
		}
		textBytes += content.Len()
		if textBytes > MaxText {
			return out, ErrInvalid
		}
		shape.Text = content.String()
		if out.Title == "" && (i.Placeholder.Type == "title" || i.Placeholder.Type == "ctrTitle") {
			out.Title = shape.Text
		}
		if rel := children[i.Blip.ID]; i.Blip.ID != "" && strings.HasSuffix(rel.Kind, "/image") {
			f := d.entries[rel.Target]
			if f != nil && f.UncompressedSize64 <= maxImageBytes && imageBytes+f.UncompressedSize64 <= maxSlideImageBytes {
				imageBytes += f.UncompressedSize64
				rc, e := d.openEntry(rel.Target)
				if e != nil {
					return out, e
				}
				shape.Image, e = io.ReadAll(io.LimitReader(rc, maxImageBytes))
				rc.Close()
				if e != nil {
					return out, e
				}
			}
		}
		out.Shapes = append(out.Shapes, shape)
	}
	return out, nil
}

// Binary slides use the current persist directory, not historical or deleted
// slide streams. MS-PPT sections 2.4.14.3 and 2.7.1 define the text references
// and the master-unit rectangle of each visible shape.
func ReadBinarySlidePage(ctx context.Context, file io.ReaderAt, size int64, page int) (SlidePage, error) {
	read, err := openBinarySlides(ctx, file, size)
	if err != nil {
		return SlidePage{}, err
	}
	return read(page)
}

func openBinarySlides(ctx context.Context, file io.ReaderAt, size int64) (slideReader, error) {
	if size <= 0 || size > maxSourceBytes {
		return nil, ErrInvalid
	}
	streams := map[string][]byte{"powerpoint document": nil, "current user": nil, "pictures": nil}
	if e := readCompound(ctx, io.NewSectionReader(file, 0, size), streams); e != nil {
		return nil, e
	}
	doc := streams["powerpoint document"]
	var read slideReader
	e := currentPowerPoint(ctx, doc, streams["current user"], func(current pptRecord, offsets map[uint32]int) error {
		var list []byte
		var width, height float64
		var pictureOffsets []uint32
		visit := func(r pptRecord) error {
			switch {
			case r.kind == 1001 && len(r.body) >= 8:
				width = float64(little.Uint32(r.body))
				height = float64(little.Uint32(r.body[4:]))
			case r.kind == 4080 && r.instance == 0:
				list = r.body
			case r.kind == 0xf007 && len(r.body) >= 32:
				if len(pictureOffsets) >= 20000 {
					return ErrInvalid
				}
				pictureOffsets = append(pictureOffsets, little.Uint32(r.body[28:]))
			}
			return nil
		}
		if e := walkPPTRecords(ctx, current.body, 0, visit); e != nil {
			return e
		}
		if width <= 0 || height <= 0 {
			return ErrInvalid
		}
		// Index the current revision once. Each page only visits its own outline.
		var starts []int
		for pos := 0; pos < len(list); {
			if err := ctx.Err(); err != nil {
				return err
			}
			r, next, err := pptAt(list, pos)
			if err != nil {
				return err
			}
			if r.kind == 1011 {
				if len(starts) >= maxPages || len(r.body) < 4 {
					return ErrInvalid
				}
				starts = append(starts, pos)
			}
			pos = next
		}
		count := len(starts)
		starts = append(starts, len(list))
		read = func(page int) (SlidePage, error) {
			result := SlidePage{Count: count, Width: width, Height: height}
			if page < 1 || page > count {
				return result, ErrInvalid
			}
			entry, pos, err := pptAt(list, starts[page-1])
			if err != nil {
				return result, err
			}
			offset, ok := offsets[little.Uint32(entry.body)]
			slide, _, err := pptAt(doc, offset)
			if !ok || err != nil || slide.kind != 1006 {
				return result, ErrInvalid
			}
			var outlines []string
			var text strings.Builder
			var start int
			for pos < starts[page] {
				r, next, err := pptAt(list, pos)
				if err != nil {
					return result, err
				}
				pos = next
				if r.kind == 3999 {
					if len(outlines) >= 2048 {
						return result, ErrInvalid
					}
					outlines = append(outlines, "")
					start = text.Len()
				}
				if len(outlines) > 0 && (r.kind == 4000 || r.kind == 4008) {
					writePPTText(r, &text)
					outlines[len(outlines)-1] = text.String()[start:]
				}
			}
			err = readBinaryShapes(ctx, slide.body, streams["pictures"], pictureOffsets, outlines, &result)
			if err == nil && len(result.Shapes) == 0 && text.Len() > 0 {
				result.Shapes = []SlideShape{{X: .05, Y: .05, W: .9, H: .9, Text: strings.TrimSpace(text.String())}}
			}
			return result, err
		}
		return nil
	})
	return read, e
}

func readBinaryShapes(ctx context.Context, slide, pictures []byte, pictureOffsets []uint32, outlines []string, result *SlidePage) error {
	var textBytes, imageBytes int
	return walkPPTRecords(ctx, slide, 0, func(r pptRecord) error {
		if r.kind != 0xf004 {
			return nil
		}
		if len(result.Shapes) >= 2048 {
			return ErrInvalid
		}
		var shape SlideShape
		var body strings.Builder
		e := walkPPTRecords(ctx, r.body, 0, func(atom pptRecord) error {
			raw := atom.body
			switch atom.kind {
			case 0xf010:
				var q [4]float64
				switch len(raw) {
				case 8:
					for i := range q {
						q[i] = float64(int16(little.Uint16(raw[2*i:])))
					}
				case 16:
					for i := range q {
						q[i] = float64(int32(little.Uint32(raw[4*i:])))
					}
				default:
					return ErrInvalid
				}
				shape.X, shape.Y = q[1]/result.Width, q[0]/result.Height
				shape.W, shape.H = (q[2]-q[1])/result.Width, (q[3]-q[0])/result.Height
			case 3998:
				if len(raw) < 4 {
					return ErrInvalid
				}
				idx := little.Uint32(raw)
				if uint64(idx) < uint64(len(outlines)) {
					appendText(&body, outlines[idx])
				}
			case 4000, 4008:
				writePPTText(atom, &body)
			case 0xf00b:
				for i := 0; i < int(atom.instance) && i*6+6 <= len(raw); i++ {
					prop := raw[i*6:]
					if little.Uint16(prop)&0x3fff != 0x104 {
						continue
					}
					index := little.Uint32(prop[2:])
					if index < 1 || uint64(index) > uint64(len(pictureOffsets)) {
						continue
					}
					img, _, e := pptAt(pictures, int(pictureOffsets[index-1]))
					if e != nil || len(img.body) > maxImageBytes {
						continue
					}
					header := img.body[:min(65, len(img.body))]
					for _, sig := range [][]byte{{0xff, 0xd8, 0xff}, {0x89, 'P', 'N', 'G', 13, 10, 26, 10}} {
						if at := bytes.Index(header, sig); at >= 0 {
							shape.Image = img.body[at:]
							break
						}
					}
				}
			}
			return nil
		})
		if e != nil {
			return e
		}
		textBytes += body.Len()
		if textBytes > MaxText {
			return ErrInvalid
		}
		if imageBytes+len(shape.Image) > maxSlideImageBytes {
			shape.Image = nil
		}
		imageBytes += len(shape.Image)
		shape.Text = strings.TrimSpace(body.String())
		if shape.Text != "" || len(shape.Image) > 0 {
			result.Shapes = append(result.Shapes, shape)
		}
		return nil
	})
}
func walkPPTRecords(ctx context.Context, data []byte, depth int, visit func(pptRecord) error) error {
	if depth > 48 {
		return ErrInvalid
	}
	for pos := 0; pos < len(data); {
		if e := ctx.Err(); e != nil {
			return e
		}
		rec, next, e := pptAt(data, pos)
		if e != nil {
			return e
		}
		pos = next
		if e = visit(rec); e != nil {
			return e
		}
		if rec.container || rec.kind == 0xf00d {
			if e = walkPPTRecords(ctx, rec.body, depth+1, visit); e != nil {
				return e
			}
		}
	}
	return nil
}

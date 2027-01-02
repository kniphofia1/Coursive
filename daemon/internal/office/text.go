// Package office extracts text from local Word and PowerPoint documents.
package office

import (
	"archive/zip"
	"context"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"strings"
	"unicode/utf8"
)

const MaxText = 800_000
const streamLimit = 64 << 20
const maxSourceBytes = 300 << 20
const maxDecompressedBytes = 512 << 20
const maxPages = 5000

var ErrInvalid = errors.New("无效、已加密或不受支持的 Office 文档")

// Read keeps paragraphs and slide order. It does not open external links,
// execute macros or interpret embedded objects.
func Read(ctx context.Context, file *os.File, ext string) (string, error) {
	text, err := readText(ctx, file, ext)
	return strings.ReplaceAll(text, "\f", "\n"), err
}

// readText marks the page breaks of a Word document with form feeds.
func readText(ctx context.Context, file *os.File, ext string) (string, error) {
	var out strings.Builder
	var err error
	switch ext {
	case ".docx", ".pptx":
		err = readOpenXML(ctx, file, ext, &out)
	case ".doc", ".ppt":
		err = readBinary(ctx, file, ext, &out)
	default:
		return "", ErrInvalid
	}
	if err != nil {
		return "", err
	}
	return strings.TrimSpace(out.String()), ctx.Err()
}

func appendText(out *strings.Builder, s string) {
	remain := MaxText - out.Len()
	if remain <= 0 {
		return
	}
	if len(s) > remain {
		for !utf8.RuneStart(s[remain]) {
			remain--
		}
		s = s[:remain]
	}
	out.WriteString(s)
}

// zip.NewReader builds its file list before the caller can check its length.
// Bound directory reads separately from the contents of the selected parts.
type zipDirectoryReader struct {
	io.ReaderAt
	remaining int
}

func (r *zipDirectoryReader) ReadAt(p []byte, off int64) (int, error) {
	if r.remaining >= 0 {
		if len(p) > r.remaining {
			return 0, ErrInvalid
		}
		r.remaining -= len(p)
	}
	return r.ReaderAt.ReadAt(p, off)
}

type officePackage struct {
	entries   map[string]*zip.File
	remaining int
}

func openPackage(file io.ReaderAt, size int64) (*officePackage, error) {
	if size <= 0 || size > maxSourceBytes {
		return nil, ErrInvalid
	}
	dir := &zipDirectoryReader{file, 4 << 20}
	archive, err := zip.NewReader(dir, size)
	if err != nil || len(archive.File) > 20000 {
		return nil, ErrInvalid
	}
	dir.remaining = -1
	entries := make(map[string]*zip.File, len(archive.File))
	for _, entry := range archive.File {
		if entries[entry.Name] != nil {
			return nil, ErrInvalid
		}
		entries[entry.Name] = entry
	}
	return &officePackage{entries: entries, remaining: maxDecompressedBytes}, nil
}

// The budget covers the bytes that are read, including partial reads and every
// reuse of an image or XML part. A video nobody opens costs nothing.
type entryReader struct {
	io.ReadCloser
	doc *officePackage
}

func (r *entryReader) Read(buf []byte) (int, error) {
	if r.doc.remaining < 0 {
		return 0, ErrInvalid
	}
	n, err := r.ReadCloser.Read(buf[:min(len(buf), r.doc.remaining+1)])
	r.doc.remaining -= n
	if r.doc.remaining < 0 {
		return 0, ErrInvalid
	}
	return n, err
}

func (p *officePackage) openEntry(name string) (io.ReadCloser, error) {
	part := p.entries[name]
	if part == nil || p.remaining < 0 || p.remaining == 0 && part.UncompressedSize64 != 0 {
		return nil, ErrInvalid
	}
	f, err := part.Open()
	if err != nil {
		return nil, fmt.Errorf("%w: %v", ErrInvalid, err)
	}
	return &entryReader{ReadCloser: f, doc: p}, nil
}

func readOpenXML(ctx context.Context, file *os.File, ext string, out *strings.Builder) error {
	st, err := file.Stat()
	if err != nil {
		return err
	}
	pkg, err := openPackage(file, st.Size())
	if err != nil {
		return err
	}
	if ext == ".docx" {
		return pkg.readXMLText(ctx, "word/document.xml", "wordprocessingml", out)
	}

	var pres struct {
		Slides []struct {
			ID       string `xml:"http://schemas.openxmlformats.org/officeDocument/2006/relationships id,attr"`
			StrictID string `xml:"http://purl.oclc.org/ooxml/officeDocument/relationships id,attr"`
		} `xml:"sldIdLst>sldId"`
	}
	if err := pkg.withXML("ppt/presentation.xml", streamLimit, func(d *xml.Decoder) error { return d.Decode(&pres) }); err != nil {
		return err
	}
	var rels struct {
		Items []struct {
			ID     string `xml:"Id,attr"`
			Type   string `xml:"Type,attr"`
			Target string `xml:"Target,attr"`
			Mode   string `xml:"TargetMode,attr"`
		} `xml:"Relationship"`
	}
	if err := pkg.withXML("ppt/_rels/presentation.xml.rels", streamLimit, func(d *xml.Decoder) error { return d.Decode(&rels) }); err != nil {
		return err
	}
	slides := make(map[string]string)
	for _, rel := range rels.Items {
		if rel.Mode != "External" && strings.HasSuffix(rel.Type, "/slide") {
			target := strings.TrimPrefix(rel.Target, "/")
			if !strings.HasPrefix(rel.Target, "/") {
				target = path.Join("ppt", target)
			}
			if strings.HasPrefix(target, "ppt/slides/") {
				slides[rel.ID] = target
			}
		}
	}
	for i, slide := range pres.Slides {
		if out.Len() >= MaxText {
			break
		}
		id := slide.ID
		if id == "" {
			id = slide.StrictID
		}
		appendText(out, fmt.Sprintf("\n\n### 第 %d 页\n\n", i+1))
		if err := pkg.readXMLText(ctx, slides[id], "drawingml", out); err != nil {
			return err
		}
	}
	return nil
}

func (p *officePackage) withXML(name string, limit uint64, read func(*xml.Decoder) error) error {
	part := p.entries[name]
	if part == nil || part.UncompressedSize64 > limit {
		return ErrInvalid
	}
	f, err := p.openEntry(name)
	if err != nil {
		return err
	}
	defer f.Close()
	return read(xml.NewDecoder(io.LimitReader(f, int64(limit)+1)))
}

func (p *officePackage) readXMLText(ctx context.Context, name, ns string, out *strings.Builder) error {
	return p.withXML(name, streamLimit, func(d *xml.Decoder) error {
		for out.Len() < MaxText {
			if err := ctx.Err(); err != nil {
				return err
			}
			token, err := d.Token()
			if errors.Is(err, io.EOF) {
				return nil
			}
			if err != nil {
				return err
			}
			switch v := token.(type) {
			case xml.StartElement:
				if !strings.Contains(v.Name.Space, "/"+ns+"/") {
					continue
				}
				switch v.Name.Local {
				case "t":
					var value string
					if err := d.DecodeElement(&value, &v); err != nil {
						return err
					}
					appendText(out, value)
				case "br":
					sep := "\n"
					for _, a := range v.Attr {
						if a.Name.Local == "type" && a.Value == "page" {
							sep = "\f"
						}
					}
					appendText(out, sep)
				case "tab":
					appendText(out, "\t")
				}
			case xml.EndElement:
				if v.Name.Local == "p" && strings.Contains(v.Name.Space, "/"+ns+"/") {
					appendText(out, "\n")
				}
			}
		}
		return nil
	})
}

package canvas

import (
	"context"
	"encoding/json"
	"encoding/xml"
	"fmt"
	"image/png"
	"io"
	"io/fs"
	"math"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"time"
	"unicode/utf16"

	"github.com/walkerkiller/coursive/daemon/internal/office"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

type StudyTextBox struct {
	Start int     `json:"start"`
	End   int     `json:"end"`
	X     float64 `json:"x"`
	Y     float64 `json:"y"`
	W     float64 `json:"w"`
	H     float64 `json:"h"`
}

type StudyPDFPage struct {
	File   string         `json:"file"`
	Width  int            `json:"width"`
	Height int            `json:"height"`
	Text   string         `json:"text"`
	Count  int            `json:"count"`
	Boxes  []StudyTextBox `json:"boxes"`
}

// Normalize helper output without changing the text referenced by saved quotes.
// Some fonts extend outside the crop box. Keep only visible glyphs whose
// half-open ranges do not bisect a UTF-16 surrogate pair.
func (p *StudyPDFPage) NormalizeBoxes() {
	units := utf16.Encode([]rune(p.Text))
	valid := func(i int) bool {
		return i >= 0 && i <= len(units) && (i == len(units) || units[i] < 0xdc00 || units[i] > 0xdfff)
	}
	boxes := p.Boxes[:0]
	for _, b := range p.Boxes {
		if len(boxes) >= 20000 {
			break
		}
		if b.End <= b.Start || !valid(b.Start) || !valid(b.End) || math.IsInf(b.W, 0) || math.IsInf(b.H, 0) {
			continue
		}
		right, bottom := min(1, b.X+b.W), min(1, b.Y+b.H)
		b.X, b.Y = max(0, b.X), max(0, b.Y)
		if !(right > b.X && bottom > b.Y) {
			continue
		}
		b.W, b.H = right-b.X, bottom-b.Y
		boxes = append(boxes, b)
	}
	p.Boxes = boxes
}

// stageStudyPDF gives a renderer that cannot inherit descriptors a private
// copy of the already checked input. It never reopens the original by name.
func StageStudyPDF(source io.Reader, output string, limit int64) (string, error) {
	file := filepath.Join(output, "source.pdf")
	dst, err := vault.CreateInput(output, "source.pdf")
	if err != nil {
		return "", err
	}
	n, copyErr := io.Copy(dst, io.LimitReader(source, limit+1))
	closeErr := dst.Close()
	if copyErr == nil {
		copyErr = closeErr
	}
	if copyErr == nil && n > limit {
		copyErr = ErrStudyLimit
	}
	if copyErr != nil {
		if d, e := os.OpenRoot(output); e == nil {
			vault.At(d).Remove("source.pdf")
			d.Close()
		}
		return "", copyErr
	}
	return file, nil
}

// Each request renders exactly one page. Images and text have independent bounded outputs.
func renderStudyPage(ctx context.Context, source, output string, page int, files ...*os.File) (StudyPDFPage, error) {
	var out StudyPDFPage
	if len(files) > 0 {
		source = "/dev/fd/3"
	}
	run := func(ctx context.Context, name string, args ...string) ([]byte, error) {
		return studyPDFCommandFiles(ctx, files, name, args...)
	}
	if page < 1 || page > 5000 {
		return out, ErrStudyInvalid
	}
	ctx, cancel := context.WithTimeout(ctx, 45*time.Second)
	defer cancel()
	if runtime.GOOS == "darwin" || runtime.GOOS == "windows" {
		exe, e := os.Executable()
		if e != nil {
			return out, e
		}
		if runtime.GOOS == "windows" {
			// Windows cannot inherit an ExtraFiles descriptor. Stage the validated
			// handle in the existing private render directory.
			if len(files) > 0 {
				source, e = StageStudyPDF(files[0], output, StudyAssetLimit)
				if e != nil {
					return out, e
				}
			}
			_, e = StudyPDFCommand(ctx, filepath.Join(filepath.Dir(exe), "pdf-notes", "coursive-pdf-notes.exe"), "study", source, output, strconv.Itoa(page))
		} else {
			_, e = run(ctx, filepath.Join(filepath.Dir(exe), "coursive-study-pdf"), source, output, strconv.Itoa(page))
		}
		if e != nil {
			return out, e
		}
		b, e := os.ReadFile(filepath.Join(output, "page.json"))
		if e != nil {
			return out, e
		}
		e = json.Unmarshal(b, &out)
		return out, e
	}
	for _, tool := range []string{"pdfinfo", "pdftoppm", "pdftotext"} {
		if _, e := exec.LookPath(tool); e != nil {
			return out, fmt.Errorf("PDF 组件未安装：请到设置 → 诊断安装 PDF 组件（poppler-utils）")
		}
	}
	info, e := run(ctx, "pdfinfo", source)
	if e != nil {
		return out, e
	}
	m := studyPDFPages.FindSubmatch(info)
	if len(m) != 2 {
		return out, ErrStudyInvalid
	}
	count, _ := strconv.Atoi(string(m[1]))
	if count < 1 || count > 5000 || page > count {
		return out, ErrStudyLimit
	}
	number := strconv.Itoa(page)
	prefix := filepath.Join(output, "page-"+number)
	if _, e = run(ctx, "pdftoppm", "-f", number, "-l", number, "-singlefile", "-scale-to", "1400", "-png", source, prefix); e != nil {
		return out, e
	}
	f, e := os.Open(prefix + ".png")
	if e != nil {
		return out, e
	}
	cfg, e := png.DecodeConfig(io.LimitReader(f, 1<<20))
	f.Close()
	if e != nil {
		return out, e
	}
	raw, e := run(ctx, "pdftotext", "-f", number, "-l", number, "-bbox", "-enc", "UTF-8", source, "-")
	if e != nil {
		return out, e
	}
	var doc struct {
		Body struct {
			Doc struct {
				Pages []struct {
					Width  float64 `xml:"width,attr"`
					Height float64 `xml:"height,attr"`
					Words  []struct {
						X1   float64 `xml:"xMin,attr"`
						Y1   float64 `xml:"yMin,attr"`
						X2   float64 `xml:"xMax,attr"`
						Y2   float64 `xml:"yMax,attr"`
						Text string  `xml:",chardata"`
					} `xml:"word"`
				} `xml:"page"`
			} `xml:"doc"`
		} `xml:"body"`
	}
	if e = xml.Unmarshal(raw, &doc); e != nil {
		return out, e
	}
	out = StudyPDFPage{File: "page-" + number + ".png", Width: cfg.Width, Height: cfg.Height, Count: count, Boxes: []StudyTextBox{}}
	offset := 0
	for _, p := range doc.Body.Doc.Pages {
		if p.Width <= 0 || p.Height <= 0 {
			return out, ErrStudyInvalid
		}
		// Poppler reports the unrotated page extent but positions words
		// on the displayed page. Match the orientation of the actual raster.
		if (cfg.Width > cfg.Height) != (p.Width > p.Height) {
			p.Width, p.Height = p.Height, p.Width
		}
		for _, w := range p.Words {
			if len(out.Boxes) >= 20000 {
				return out, ErrStudyLimit
			}
			if out.Text != "" {
				out.Text += " "
				offset++
			}
			start := offset
			out.Text += w.Text
			offset += len(utf16.Encode([]rune(w.Text)))
			out.Boxes = append(out.Boxes, StudyTextBox{Start: start, End: offset, X: w.X1 / p.Width, Y: w.Y1 / p.Height, W: (w.X2 - w.X1) / p.Width, H: (w.Y2 - w.Y1) / p.Height})
		}
	}
	return out, nil
}

func (l *Service) StudyPDFPage(ctx context.Context, lecture, source string, page int) (StudyPDFPage, error) {
	return l.canvasPDFPage(ctx, lecture, source, page, false)
}

func (l *Service) NotebookPDFPage(ctx context.Context, id, source string, page int) (StudyPDFPage, error) {
	return l.canvasPDFPage(ctx, id, source, page, true)
}

// PDF page images are rebuilt locally from the original. The hidden directory
// is outside the folder-sync and backup inventory.
func StudyPDFCacheDir(canvasDir, source string) string {
	return canvasDir + "/.study-cache/" + StudyHash(source)
}

// The source digest belongs only to the private Office cache. The client
// receives the same page representation for PDFs and Office documents.
type cachedPDFPage struct {
	StudyPDFPage
	SourceHash string `json:"source_sha256,omitempty"`
}

func pagePNG(base, hash string) string {
	if hash != "" {
		base += "-" + hash[:12]
	}
	return base + ".png"
}

func cachedPage(ctx context.Context, root *os.Root, dir string, page int, hash string) (StudyPDFPage, bool) {
	base := dir + "/page-" + strconv.Itoa(page)
	var p cachedPDFPage
	if _, err := vault.ReadLibraryJSON(ctx, root, base+".json", 8<<20, &p); err != nil ||
		p.SourceHash != hash || p.File != pagePNG(base, hash) || p.Count < page || p.Count > 5000 ||
		p.Width <= 0 || p.Height <= 0 || len(p.Text) > office.MaxText || len(p.Boxes) > 20000 {
		return StudyPDFPage{}, false
	}
	if st, err := root.Lstat(p.File); err != nil || !st.Mode().IsRegular() || st.Size() == 0 {
		return StudyPDFPage{}, false
	}
	p.NormalizeBoxes()
	return p.StudyPDFPage, true
}

func (l *Service) pdfPagePNG(ctx context.Context, f *os.File, page int) (StudyPDFPage, []byte, error) {
	temp, e := os.MkdirTemp("", "coursive-pdf-page-")
	if e != nil {
		return StudyPDFPage{}, nil, e
	}
	defer os.RemoveAll(temp)
	out, e := l.renderPage(ctx, "", temp, page, f)
	if e != nil {
		return out, nil, e
	}
	if !vault.ValidSegment(out.File) {
		return out, nil, ErrStudyInvalid
	}
	scratch, e := vault.OpenExternalRoot(temp)
	if e != nil {
		return out, nil, e
	}
	defer scratch.Close()
	pngFile, e := vault.OpenFile(scratch, out.File)
	if e != nil {
		return out, nil, e
	}
	defer pngFile.Close()
	image, e := io.ReadAll(io.LimitReader(pngFile, 8<<20+1))
	if e != nil {
		return out, nil, e
	}
	if len(image) > 8<<20 {
		return out, nil, ErrStudyLimit
	}
	return out, image, nil
}

func (l *Service) canvasPDFPage(ctx context.Context, id, source string, page int, notebook bool) (StudyPDFPage, error) {
	var out StudyPDFPage
	if page < 1 || page > 5000 || !PagedDocument(source) {
		return out, ErrStudyInvalid
	}
	var root *os.Root
	var canvasDir string
	var e error
	if notebook {
		root, canvasDir, e = l.notebookRoot(id)
	} else {
		l.Entities.Lock()
		root, canvasDir, e = l.StudyRoot(ctx, id)
		l.Entities.Unlock()
	}
	if e != nil {
		return out, e
	}
	defer root.Close()
	if !strings.HasPrefix(source, "materials/") && !strings.HasPrefix(source, canvasDir+"/study-assets/") {
		return out, ErrStudyInvalid
	}
	f, e := OpenStudySource(root, canvasDir, source)
	if e != nil {
		return out, e
	}
	defer f.Close()
	hash, ext := "", path.Ext(source)
	if office.Supported(ext) {
		if hash, e = officeHash(ctx, f); e != nil {
			return out, e
		}
	}
	dir := StudyPDFCacheDir(canvasDir, source)
	if e := CheckedStudyDir(root, dir, true); e != nil {
		return out, e
	}
	cached := dir + "/page-" + strconv.Itoa(page) + ".json"
	if p, ok := cachedPage(ctx, root, dir, page, hash); ok {
		return p, nil
	}
	var image []byte
	if hash != "" {
		out, image, e = officePagePNG(ctx, f, ext, page)
		out.File = pagePNG("page-"+strconv.Itoa(page), hash)
	} else {
		out, image, e = l.pdfPagePNG(ctx, f, page)
	}
	if e != nil {
		return out, e
	}
	out.File = dir + "/" + out.File
	l.Entities.Lock()
	defer l.Entities.Unlock()
	if e = filecommit.PrivateBytes(root, out.File, image); e != nil {
		return out, e
	}
	b, e := json.Marshal(cachedPDFPage{out, hash})
	if e != nil {
		return out, e
	}
	e = filecommit.PrivateBytes(root, cached, b)
	// Keep the current saved page and at most 32 recent page images in this document's cache.
	entries, _ := fs.ReadDir(root.FS(), dir)
	type cachedPage struct {
		name string
		at   int64
	}
	var candidates []cachedPage
	pinned := map[string]bool{out.File: true}
	if doc, err := ReadStudy(root, canvasDir); err == nil {
		for _, o := range doc.Objects {
			pinned[o.Path] = true
		}
	}
	for _, entry := range entries {
		if strings.HasPrefix(entry.Name(), "page-") && strings.HasSuffix(entry.Name(), ".png") && !pinned[dir+"/"+entry.Name()] {
			if info, err := entry.Info(); err == nil {
				candidates = append(candidates, cachedPage{entry.Name(), info.ModTime().UnixNano()})
			}
		}
	}
	sort.Slice(candidates, func(i, j int) bool { return candidates[i].at > candidates[j].at })
	for i := 32; i < len(candidates); i++ {
		name := candidates[i].name
		vault.At(root).Remove(dir + "/" + name)
		number, _, _ := strings.Cut(strings.TrimPrefix(strings.TrimSuffix(name, ".png"), "page-"), "-")
		vault.At(root).Remove(dir + "/page-" + number + ".json")
	}

	return out, e
}

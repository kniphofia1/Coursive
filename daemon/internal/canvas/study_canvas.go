package canvas

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"os"
	"path"
	"regexp"
	"slices"
	"strings"
	"unicode/utf8"

	"github.com/walkerkiller/coursive/daemon/internal/canvasfiles"
	"github.com/walkerkiller/coursive/daemon/internal/pluginfabric"
	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

const StudyDocumentLimit = 32 << 20

const StudyAssetLimit = 300 << 20

var ErrStudyConflict = errors.New("画布已被另一个窗口修改，请保留当前副本并重新打开")

var ErrStudyLimit = errors.New("画布或导入文件超过限制")

var ErrStudyInvalid = errors.New("无效的学习画布")

type StudyLayer struct {
	ID      string `json:"id"`
	Name    string `json:"name"`
	Visible bool   `json:"visible"`
	Locked  bool   `json:"locked"`
}

type StudyCamera struct {
	X float64 `json:"x"`
	Y float64 `json:"y"`
	Z float64 `json:"z"`
}

type StudySection struct {
	Color uint32 `json:"color"`
}

type StudyObject struct {
	PaperWidth   float64           `json:"paper_width,omitempty"`
	ReadingMarks []json.RawMessage `json:"reading_marks,omitempty"`
	Section      *StudySection     `json:"section,omitempty"`
	SectionID    string            `json:"section_id,omitempty"`
	Portal       string            `json:"portal,omitempty"`
	MediaRef     *MediaRef         `json:"media_ref,omitempty"`
	// Store extension records verbatim, including fields from newer peers.
	AnchorLinks     []json.RawMessage        `json:"anchor_links,omitempty"`
	TermScope       string                   `json:"term_scope,omitempty"`
	TermSlug        string                   `json:"term_slug,omitempty"`
	Transcript      *pluginfabric.Transcript `json:"transcript,omitempty"`
	SRS             *pluginfabric.SRS        `json:"srs,omitempty"`
	OriginAnchor    *PDFOrigin               `json:"origin_anchor,omitempty"`
	Format          string                   `json:"format,omitempty"`
	ContentScale    float64                  `json:"content_scale,omitempty"`
	Rotation        float64                  `json:"rotation,omitempty"`
	QuarterTurns    int                      `json:"quarter_turns,omitempty"`
	ID              string                   `json:"id"`
	Type            string                   `json:"type"`
	Layer           string                   `json:"layer"`
	X               float64                  `json:"x"`
	Y               float64                  `json:"y"`
	W               float64                  `json:"w"`
	H               float64                  `json:"h"`
	Title           string                   `json:"title"`
	HeaderTitle     string                   `json:"header_title,omitempty"`
	Text            string                   `json:"text,omitempty"`
	Path            string                   `json:"path,omitempty"`
	Source          string                   `json:"source,omitempty"`
	DocumentID      string                   `json:"document_id,omitempty"`
	Page            int                      `json:"page,omitempty"`
	PageCount       int                      `json:"page_count,omitempty"`
	PageAspect      float64                  `json:"page_aspect,omitempty"`
	TextBoxes       []StudyTextBox           `json:"text_boxes,omitempty"`
	Generation      string                   `json:"generation,omitempty"`
	Blocks          []StudyBlock             `json:"blocks,omitempty"`
	Sources         []StudyAnchor            `json:"sources,omitempty"`
	Responses       map[string]string        `json:"responses,omitempty"`
	ConversationID  string                   `json:"conversation_id,omitempty"`
	Collapsed       bool                     `json:"collapsed,omitempty"`
	PositionLocked  bool                     `json:"position_locked,omitempty"`
	ExpandedH       float64                  `json:"expanded_h,omitempty"`
	FitContent      bool                     `json:"fit_content,omitempty"`
	SourceLectureID string                   `json:"source_lecture_id,omitempty"`
	OriginalPath    string                   `json:"original_path,omitempty"`
	PDFPaged        bool                     `json:"pdf_paged,omitempty"`
	PDFColumn       string                   `json:"pdf_column,omitempty"`
	Origin          *StudyOrigin             `json:"origin,omitempty"`
}

type StudyStroke struct {
	Space        string       `json:"space,omitempty"`
	MarginDomain bool         `json:"margin_domain,omitempty"`
	ID           string       `json:"id"`
	Layer        string       `json:"layer"`
	Anchor       string       `json:"anchor,omitempty"`
	Tool         string       `json:"tool"`
	Color        uint32       `json:"color"`
	Width        float64      `json:"width"`
	Points       [][3]float64 `json:"points"`
	Gesture      string       `json:"gesture,omitempty"`
	Page         int          `json:"page,omitempty"`
	Brush        *StudyBrush  `json:"brush,omitempty"`
}

// StudyDocument is a lecture-local vector document, not a Markdown note. See spec 0019.
type StudyDocument struct {
	InkBeautify   []InkBeautifyGroup `json:"ink_beautify,omitempty"`
	BaseHash      string             `json:"base_hash,omitempty"`
	Version       int                `json:"version"`
	Revision      int64              `json:"revision"`
	Camera        StudyCamera        `json:"camera"`
	Layers        []StudyLayer       `json:"layers"`
	Objects       []StudyObject      `json:"objects"`
	Strokes       []StudyStroke      `json:"strokes"`
	Connections   []StudyConnection  `json:"connections,omitempty"`
	DeskDecisions []DeskDecision     `json:"desk_decisions,omitempty"`
	AppliedRuns   []string           `json:"applied_runs,omitempty"`
	// PluginObjects are what plugins put on the canvas, in the shared
	// CanvasObject contract (docs/specs/0032-ui-extension-protocol.md). They
	// need version 5, so an app that cannot show them refuses the document
	// instead of dropping them on save.
	PluginObjects []pluginfabric.CanvasObject `json:"plugin_objects,omitempty"`
}

func EmptyStudy() StudyDocument {
	return StudyDocument{Version: 1, Camera: StudyCamera{X: 40, Y: 70, Z: 0.75}, Layers: []StudyLayer{{ID: "main", Name: "学习笔记", Visible: true}}, Objects: []StudyObject{{ID: "lecture", Type: "lecture", Layer: "main", X: 0, Y: 0, W: 880, H: 550, Title: "课程视频"}}, Strokes: []StudyStroke{}}
}

func StudyID() string {
	b := make([]byte, 16)
	if _, e := rand.Read(b); e != nil {
		panic(e)
	}
	return hex.EncodeToString(b)
}

func finite(v float64) bool { return !math.IsNaN(v) && !math.IsInf(v, 0) && math.Abs(v) <= 1e9 }

func ValidStudyID(v string) bool {
	return len(v) > 0 && len(v) <= 100 && !strings.ContainsAny(v, "/\\\x00")
}

func IsStudyDir(rel string) bool {
	return strings.HasPrefix(rel, "spaces/")
}

// checkedStudyDir rejects symlinks, including those that remain inside the root.
func CheckedStudyDir(root *os.Root, rel string, create bool) error {
	if !IsStudyDir(rel) {
		return ErrStudyInvalid
	}
	return CheckedLibraryDir(root, rel, create)
}

func ReadStudy(root *os.Root, dir string) (StudyDocument, error) {
	board, err := root.OpenRoot(dir)
	if err != nil {
		return StudyDocument{}, err
	}
	defer board.Close()
	view, err := canvasfiles.Current(board)
	if errors.Is(err, os.ErrNotExist) {
		return EmptyStudy(), nil
	}
	if err == nil && view.Document == nil && !view.Incomplete {
		empty, e := canvasfiles.Empty(root, dir)
		if e != nil {
			return StudyDocument{}, e
		}
		if empty {
			return EmptyStudy(), nil
		}
	}
	if errors.Is(err, canvasfiles.ErrIncomplete) || err == nil && view.Document == nil {
		return StudyDocument{}, errors.Join(ErrStudyConflict, canvasfiles.ErrIncomplete)
	}
	if err != nil {
		return StudyDocument{}, err
	}
	raw, token := view.Document, view.Token
	var d StudyDocument
	if err := json.Unmarshal(raw, &d); err != nil {
		return d, fmt.Errorf("画布文件无法读取：%w", err)
	}
	d.Camera = EmptyStudy().Camera
	d.BaseHash = token
	return d, nil
}

const MaxStudyObjects = 2000

const MaxStudyStrokes = 30000

const StudyPositionLockFormat = 8

const StudyInkFormat = 10
const DeskDecisionFormat = 9
const StudyAnchorFormat = 9

func ValidateStudy(d StudyDocument, root *os.Root, dir string, standalone bool) error {
	return ValidateStudyMaterials(d, root, dir, standalone, nil)
}

func ValidateStudyMaterials(d StudyDocument, root *os.Root, dir string, standalone bool, allowed map[string]bool) error {
	return validateStudy(d, root, dir, standalone, allowed, nil)
}

func materialPaths(d StudyDocument) map[string]bool {
	paths := map[string]bool{}
	for _, o := range d.Objects {
		paths[o.Path], paths[o.Source] = true, true
	}
	return paths
}

// An expanded page names its picture in the cache of its document. The picture
// is drawn again on a device that does not have it.
var cachedPageFile = regexp.MustCompile(`^[0-9a-f]{64}/page-[1-9][0-9]{0,3}(-[0-9a-f]{12})?\.png$`)

// validateStudy lets a file in known be missing. A card outlives its material,
// which may be deleted elsewhere or not have arrived on this device.
func validateStudy(d StudyDocument, root *os.Root, dir string, standalone bool, allowed, known map[string]bool) error {
	invalid := func(s string) error { return fmt.Errorf("%w：%s", ErrStudyInvalid, s) }
	if len(d.AppliedRuns) > 256 {
		return ErrStudyLimit
	}
	for _, id := range d.AppliedRuns {
		if !ValidStudyID(id) {
			return ErrStudyInvalid
		}
	}
	if (d.Version < 1 || d.Version > StudyInkFormat) || d.Revision < 0 {
		return invalid("版本")
	}
	if len(d.Layers) < 1 || len(d.Layers) > 32 || len(d.Objects) > MaxStudyObjects || len(d.Strokes) > MaxStudyStrokes {
		return ErrStudyLimit
	}
	layers := map[string]bool{}
	ids := map[string]bool{}
	objects := map[string]bool{}
	lectures := 0
	for _, a := range d.Layers {
		if !ValidStudyID(a.ID) || layers[a.ID] || len(a.Name) > 240 {
			return invalid("图层")
		}
		layers[a.ID] = true
	}
	asset := func(p string, localCache bool) bool {
		if p == "" {
			return true
		}
		if allowed != nil {
			return allowed[p]
		}
		if strings.HasPrefix(p, "materials/") {
			if !canvasfiles.PortablePath(p) {
				return false
			}
			prefix := path.Dir(path.Dir(dir))
			if e := CheckedLibraryDir(root, prefix+"/"+path.Dir(p), false); e != nil {
				return known[p] && errors.Is(e, os.ErrNotExist)
			}
			info, e := root.Lstat(prefix + "/" + p)
			return e == nil && info.Mode().IsRegular() || known[p] && errors.Is(e, os.ErrNotExist)
		}
		if !canvasfiles.PortablePath(p) || (!strings.HasPrefix(p, dir+"/study-assets/") && !(localCache && strings.HasPrefix(p, dir+"/.study-cache/"))) {
			return false
		}
		if err := CheckedStudyDir(root, path.Dir(p), false); err != nil {
			return errors.Is(err, os.ErrNotExist)
		}
		st, err := root.Lstat(p)
		return errors.Is(err, os.ErrNotExist) || err == nil && st.Mode().IsRegular()
	}
	for _, a := range d.Objects {
		if a.Section != nil && (a.Type != "text" || a.SectionID != "" || a.Portal != "") || a.SectionID != "" && !ValidStudyID(a.SectionID) || a.Portal != "" && (a.Type != "text" || len(a.Portal) > 4096 || !strings.HasPrefix(a.Portal, "coursive://canvas/")) {
			return invalid("分区或引用卡")
		}
		if a.Type != "widget" && a.Format != "" && (a.Type != "text" || (a.Format != "text" && a.Format != "markdown")) {
			return invalid("卡片文字格式")
		}
		if a.PaperWidth != 0 && (!finite(a.PaperWidth) || a.PaperWidth < 240 || a.PaperWidth > 2400) || len(a.ReadingMarks) > 4096 {
			return invalid("排版或标记")
		}
		for _, raw := range a.ReadingMarks {
			var mark struct {
				Style  string      `json:"style"`
				Anchor StudyAnchor `json:"anchor"`
			}
			if d.Version < 10 || len(raw) > 32000 || json.Unmarshal(raw, &mark) != nil || mark.Anchor.ObjectID != a.ID || mark.Anchor.Quote == "" {
				return invalid("阅读标记")
			}
			switch mark.Style {
			case "yellow", "green", "blue", "purple", "underline", "strike":
			default:
				return invalid("阅读标记样式")
			}
		}
		if a.PositionLocked && d.Version < StudyPositionLockFormat {
			return invalid("卡片位置锁定需要画布格式 8")
		}
		if a.ContentScale != 0 && (d.Version < 7 || !finite(a.ContentScale) || a.ContentScale < 0.05 || a.ContentScale > 20) {
			return invalid("卡片比例或画布版本")
		}
		if a.QuarterTurns < 0 || a.QuarterTurns > 3 || (a.QuarterTurns != 0 && (d.Version < 4 || (d.Version < 6 && a.Type != "image"))) || !finite(a.Rotation) || math.Abs(a.Rotation) > math.Pi || (a.Rotation != 0 && d.Version < 6) {
			return invalid("旋转角度或画布版本")
		}
		if d.Version < StudyAnchorFormat && a.hasAnchorData() {
			return invalid("锚点和术语需要画布格式 9")
		}
		if ((a.TermScope != "" || a.TermSlug != "") && !ValidTerm(a.TermScope, a.TermSlug)) || len(a.AnchorLinks) > 256 {
			return invalid("锚点")
		}
		for _, link := range a.AnchorLinks {
			if len(link) > 16384 || !json.Valid(link) {
				return invalid("锚点")
			}
		}
		if a.PDFColumn != "" && !ValidStudyID(a.PDFColumn) {
			return invalid("PDF 列标识")
		}
		if a.MediaRef != nil && (a.Type != "video" && !(a.Type == "text" && a.Generation == "transcript") || !a.MediaRef.Valid()) {
			return invalid("视频标识")
		}
		if a.Transcript != nil && (!(a.Type == "video" && a.MediaRef != nil || a.Type == "text" && a.Generation == "transcript" && a.Transcript.Provider != "" || a.Type == "note" && a.Transcript.Provider == "") || !a.Transcript.Valid()) {
			return invalid("字幕时间轴")
		}
		if !a.SRS.Valid() {
			return invalid("复习状态")
		}
		if a.OriginAnchor != nil && (a.Type != "text" || !a.OriginAnchor.Valid()) {
			return ErrStudyInvalid
		}
		if a.Origin != nil && !a.Origin.valid() {
			return invalid("卡片来源")
		}
		cached, inCache := strings.CutPrefix(a.Path, dir+"/.study-cache/")
		cachePage := a.Type == "pdfdoc" || a.Type == "pdf" && inCache && PagedDocument(a.Source) && cachedPageFile.MatchString(cached)
		if !ValidStudyID(a.ID) || ids[a.ID] || !layers[a.Layer] || !finite(a.X) || !finite(a.Y) || !finite(a.W) || !finite(a.H) || a.W < 24 || a.H < 24 || a.W > 100000 || a.H > 100000 || len(a.Title) > 960 || len(a.HeaderTitle) > 960 || len(a.Text) > 800000 || !utf8.ValidString(a.Text) || !asset(a.Path, cachePage) || !asset(a.Source, false) {
			return invalid("卡片或素材引用")
		}
		if a.Type == "conversation" && !ValidStudyID(a.ConversationID) {
			return invalid("对话标识")
		}
		if !finite(a.ExpandedH) || a.ExpandedH < 0 || a.ExpandedH > 100000 {
			return invalid("折叠高度")
		}
		switch a.Type {
		case "widget", "pdfdoc", "conversation", "lecture", "text", "image", "pdf", "video", "note", "explanation", "knowledge", "practice":
		default:
			return invalid("卡片类型")
		}
		if a.Page < 0 || a.PageCount < 0 || a.PageCount > 5000 || len(a.TextBoxes) > 20000 {
			return invalid("文档页码或文字位置")
		}
		if a.Type == "pdfdoc" && (!finite(a.PageAspect) || a.PageAspect <= 0 || a.Source == "" || a.Page < 1 || a.Page > a.PageCount) {
			return invalid("分页文档")
		}
		if (a.Type == "image" || a.Type == "pdf" || a.Type == "video") && a.Path == "" && !(a.Type == "video" && (a.MediaRef != nil || a.OriginalPath != "" || (a.Generation == "desk-lecture" && ValidStudyID(a.DocumentID)))) {
			return invalid("缺少素材")
		}
		if a.Type == "lecture" {
			lectures++
			if a.ID != "lecture" {
				return invalid("课次视频标识")
			}
		}
		ids[a.ID] = true
		objects[a.ID] = true
		if e := validateStudyContent(a); e != nil {
			return e
		}
	}
	if standalone && lectures != 0 {
		return invalid("独立画布包含录课")
	}
	n := 0
	for _, a := range d.Strokes {
		switch a.Space {
		case "", "world":
		case "pdf_page_norm", "md_doc_local":
			if d.Version < StudyInkFormat || a.Anchor == "" || (a.Space == "pdf_page_norm" && (a.Page < 1 || a.Page > 5000)) || (a.Space == "md_doc_local" && a.Page != 0) {
				return invalid("批注空间")
			}
		default:
			return invalid("笔迹空间")
		}
		if !ValidStudyID(a.ID) || ids[a.ID] || !layers[a.Layer] || (a.Width < 0.1 && a.Space != "pdf_page_norm" && a.Space != "md_doc_local") || a.Width <= 0 || a.Width > 200 || !finite(a.Width) || (a.Tool != "pen" && a.Tool != "highlighter") || len(a.Points) < 1 {
			return invalid("笔迹")
		}
		if a.Anchor != "" && !objects[a.Anchor] {
			return invalid("笔迹锚点")
		}
		if a.Gesture != "" && !ValidStudyID(a.Gesture) {
			return invalid("笔画标识")
		}
		if a.Brush != nil {
			b := a.Brush
			if !finite(b.Opacity) || b.Opacity < .05 || b.Opacity > 1 || !finite(b.Pressure) || b.Pressure < 0 || b.Pressure > 1 || !finite(b.Smoothing) || b.Smoothing < 0 || b.Smoothing > 1 {
				return invalid("笔刷设置")
			}
			for _, v := range []*float64{b.TaperStart, b.TaperEnd, b.VelocityPressure} {
				if v != nil && (!finite(*v) || *v < 0 || *v > 1) {
					return invalid("笔锋设置")
				}
			}
			switch b.Family {
			case "ballpoint", "fountain", "pencil", "brush", "highlighter":
			default:
				return invalid("笔刷类型")
			}
		}
		ids[a.ID] = true
		n += len(a.Points)
		if n > 500000 {
			return ErrStudyLimit
		}
		for _, p := range a.Points {
			if !finite(p[0]) || !finite(p[1]) || p[2] < 0 || p[2] > 1 || !finite(p[2]) {
				return invalid("笔迹坐标")
			}
		}
	}
	if len(d.PluginObjects) > 0 && d.Version < 5 {
		return invalid("插件对象需要画布版本 5")
	}
	if len(d.Objects)+len(d.PluginObjects) > MaxStudyObjects {
		return ErrStudyLimit
	}
	for _, o := range d.PluginObjects {
		if err := o.Validate(); err != nil {
			return fmt.Errorf("%w：%v", ErrStudyInvalid, err)
		}
		if ids[o.ID] || objects[o.ID] {
			return invalid("插件对象标识重复")
		}
		ids[o.ID], objects[o.ID] = true, true
	}
	if !validInkPresentation(d) {
		return invalid("整理笔迹")
	}
	if len(d.Connections) > 4000 {
		return ErrStudyLimit
	}
	validEdge := func(edge string) bool {
		switch edge {
		case "", "top", "right", "bottom", "left":
			return true
		}
		return false
	}
	for _, c := range d.Connections {
		// A deleted stroke remains an explicitly stale locator until undo or rebind.
		sourceInk := c.AnchorLink != nil && c.AnchorLink.Source.Kind == "ink" && slices.Contains(c.AnchorLink.Source.StrokeIDs, c.From)
		targetInk := c.AnchorLink != nil && c.AnchorLink.Target.Kind == "ink" && slices.Contains(c.AnchorLink.Target.StrokeIDs, c.To)
		if !ValidStudyID(c.ID) || ids[c.ID] || (!objects[c.From] && !sourceInk) || (!objects[c.To] && !targetInk) || c.From == c.To || len(c.Label) > 960 {
			return invalid("知识关联")
		}
		if a := c.AnchorLink; a != nil && (d.Version < StudyInkFormat || !a.Valid() || a.ID != c.ID || a.Source.Card != c.From || a.Target.Card != c.To || a.Source.CanvasID != "" || a.Target.CanvasID != "") {
			return invalid("连线定位")
		}
		if !validEdge(c.FromEdge) || !validEdge(c.ToEdge) || (c.FromEdge == "") != (c.ToEdge == "") {
			return invalid("连线端点")
		}
		ids[c.ID] = true
	}
	return nil
}

type StudyImport struct {
	Objects []StudyObject `json:"objects"`
}

func OpenStudySource(r *os.Root, dir, rel string) (*os.File, error) {
	if strings.HasPrefix(rel, "materials/") && canvasfiles.PortablePath(rel) {
		var space spaces.Space
		base := path.Dir(path.Dir(dir))
		if err := spaces.Read(r, base+"/space.json", &space); err != nil {
			return nil, err
		}
		if space.Dir() != base {
			return nil, ErrStudyInvalid
		}
		for _, m := range space.Materials {
			if m.Path == rel {
				return vault.OpenFile(r, base+"/"+rel)
			}
		}
		return nil, os.ErrNotExist
	}
	if !canvasfiles.PortablePath(rel) || !strings.HasPrefix(rel, dir+"/") {
		return nil, ErrStudyInvalid
	}
	if err := CheckedStudyDir(r, path.Dir(rel), false); err != nil {
		return nil, err
	}
	st, e := r.Lstat(rel)
	if e != nil {
		return nil, e
	}
	if !st.Mode().IsRegular() {
		return nil, ErrStudyInvalid
	}
	return r.Open(rel)
}

func (l *Service) StudyRoot(ctx context.Context, id string) (*os.Root, string, error) {
	if IsStandalone(ctx, id) {
		return l.notebookRoot(id)
	}
	g := l.Native.Snapshot()
	b, ok := g.Lecture(id)
	if !ok {
		if _, _, _, e := l.courses.EnsureLecture(ctx, id); e != nil {
			return nil, "", e
		}
		g = l.Native.Snapshot()
		b, ok = g.Lecture(id)
		if !ok {
			return nil, "", os.ErrNotExist
		}
	}
	return l.boardRoot(b)
}

func (l *Service) boardRoot(b spaces.Canvas) (*os.Root, string, error) {
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return nil, "", err
	}
	dir := b.Dir(l.Native.Snapshot().Spaces[b.SpaceID])
	if err = CheckedStudyDir(root, dir, false); err != nil {
		root.Close()
		return nil, "", err
	}
	return root, dir, nil
}

func (l *Service) StudyCanvas(ctx context.Context, id string) (StudyDocument, error) {
	if IsStandalone(ctx, id) {
		return l.NotebookCanvas(ctx, id, nil)
	}
	defer l.Entities.Acquire(l.boardKey(id))()
	// StudyRoot can provision a new lecture. Leave that to the first write.
	board, ok := l.Native.Snapshot().Lecture(id)
	if !ok {
		if _, err := l.Store.Lecture(ctx, id); err != nil {
			return StudyDocument{}, err
		}
		return EmptyStudy(), nil
	}
	r, dir, e := l.boardRoot(board)
	if e != nil {
		return StudyDocument{}, e
	}
	defer r.Close()
	return ReadStudy(r, dir)
}

func (l *Service) SaveStudyCanvas(ctx context.Context, id string, d StudyDocument) (StudyDocument, error) {
	defer l.Entities.Acquire(l.boardKey(id))()
	r, dir, e := l.StudyRoot(ctx, id)
	if e != nil {
		return d, e
	}
	defer r.Close()
	return l.SaveStudy(ctx, r, dir, id, d)
}

func (l *Service) SaveStudy(ctx context.Context, r *os.Root, dir, id string, d StudyDocument) (StudyDocument, error) {
	return l.saveStudyDecision(ctx, r, dir, id, d, nil, nil)
}

// saveStudyDecision takes cards that come back from an earlier revision in
// restored. What they refer to may be gone, as for cards still on the canvas.
func (l *Service) saveStudyDecision(ctx context.Context, r *os.Root, dir, id string, d StudyDocument, restored []StudyObject, decision *DeskDecision, patches ...canvasfiles.DeskPatch) (StudyDocument, error) {
	var boardMeta spaces.Canvas
	if e := spaces.Read(r, dir+"/canvas.json", &boardMeta); e != nil {
		return d, e
	}
	old, e := ReadStudy(r, dir)
	if e != nil {
		return d, e
	}
	if old.Revision != d.Revision || d.BaseHash != "" && d.BaseHash != old.BaseHash {
		return d, ErrStudyConflict
	}
	known := old
	known.Objects = slices.Concat(old.Objects, restored)
	// Decisions are daemon-owned. Ordinary card edits cannot erase or forge receipts.
	d.DeskDecisions = old.DeskDecisions
	if decision == nil {
		preserveOmittedAnchors(&d, old)
	}
	if decision != nil {
		d.Version = max(d.Version, DeskDecisionFormat)
		d.DeskDecisions = append([]DeskDecision(nil), old.DeskDecisions...)
		replaced := false
		for i, current := range d.DeskDecisions {
			if current.ID == decision.ID {
				d.DeskDecisions[i] = *decision
				replaced = true
				break
			}
		}
		if !replaced {
			d.DeskDecisions = append(d.DeskDecisions, *decision)
		}
	}
	if id == "" {
		if e := l.checkCourseReferences(ctx, boardMeta, known, d); e != nil {
			return d, e
		}
	}
	for _, object := range d.Objects {
		if object.Origin != nil {
			if _, exists := l.Native.Snapshot().Canvases[object.Origin.CanvasID]; !exists {
				retained := false
				for _, prior := range known.Objects {
					if prior.ID == object.ID && prior.Origin != nil && *prior.Origin == *object.Origin {
						retained = true
						break
					}
				}
				if !retained {
					return d, ErrStudyInvalid
				}
			}
		}
		if id != "" && object.Type == "video" && object.OriginalPath != "" && object.Path == "" {
			f, err := l.StudyCourseSource(ctx, id, object.OriginalPath)
			if err != nil && !errors.Is(err, os.ErrNotExist) {
				return d, err
			}
			if f != nil {
				f.Close()
			}
		}
	}
	for _, stroke := range d.Strokes {
		if b := stroke.Brush; b != nil {
			for _, v := range []*float64{b.TaperStart, b.TaperEnd, b.VelocityPressure} {
				if v != nil && finite(*v) {
					*v = min(1, max(0, *v))
				}
			}
		}
	}
	if e = validateStudy(d, r, dir, id == "", nil, materialPaths(known)); e != nil {
		return d, e
	}
	if old.Version > d.Version {
		return d, ErrStudyInvalid
	}
	if d.Version < StudyPositionLockFormat {
		for _, card := range old.Objects {
			if card.PositionLocked {
				return d, ErrStudyInvalid
			}
		}
	}
	d.Camera = old.Camera
	d.Revision++
	d.BaseHash = ""
	b, e := json.Marshal(d)
	if e != nil {
		return d, e
	}
	if len(b) > StudyDocumentLimit {
		return d, ErrStudyLimit
	}
	board, e := r.OpenRoot(dir)
	if e != nil {
		return d, e
	}
	defer board.Close()
	var v canvasfiles.View
	if decision != nil {
		v, e = canvasfiles.SaveDeskChange(board, old.BaseHash, decision.ID, b, patches...)
	} else {
		v, e = canvasfiles.SaveCurrent(board, old.BaseHash, b)
	}
	if errors.Is(e, canvasfiles.ErrConflict) || errors.Is(e, canvasfiles.ErrIncomplete) {
		return d, errors.Join(ErrStudyConflict, e)
	}
	if e != nil {
		return d, e
	}
	d.BaseHash = v.Token
	l.published(r, boardMeta.ID, &d)
	if l.PublishInk != nil {
		scope := boardMeta.ID
		if delta := InkChanges(old, d); len(delta) > 0 {
			l.PublishInk(StudyHash(scope), delta)
		}
	}
	return d, nil
}

func (l *Service) StudySource(ctx context.Context, id, rel string) (*os.File, error) {
	defer l.Entities.Acquire(l.boardKey(id))()
	r, dir, e := l.StudyRoot(ctx, id)
	if e != nil {
		return nil, e
	}
	defer r.Close()
	if strings.HasPrefix(rel, "spaces/") {
		base := path.Dir(path.Dir(dir)) + "/"
		if local, ok := strings.CutPrefix(rel, base); ok && strings.HasPrefix(local, "materials/") {
			if !IsStandalone(ctx, id) {
				assets, err := l.Store.Assets(ctx, id)
				if err != nil {
					return nil, err
				}
				for _, a := range assets {
					if a.Path == rel {
						return vault.OpenFile(r, rel)
					}
				}
			}
			return nil, ErrStudyInvalid
		}
	}
	return OpenStudySource(r, dir, rel)
}

func (l *Service) ApplySyncFiles(fn func() error) error {
	l.Entities.Lock()
	defer l.Entities.Unlock()
	l.Commits.Lock()
	defer l.Commits.Unlock()
	return fn()
}

package library

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"os"
	"path"
	"path/filepath"
	"strings"
	"unicode/utf8"

	"github.com/walkerkiller/coursive/daemon/internal/canvasfiles"
	"github.com/walkerkiller/coursive/daemon/internal/filecommit"
	"github.com/walkerkiller/coursive/daemon/internal/pluginfabric"
	"github.com/walkerkiller/coursive/daemon/internal/store"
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
type StudyObject struct {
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
	ID      string       `json:"id"`
	Layer   string       `json:"layer"`
	Anchor  string       `json:"anchor,omitempty"`
	Tool    string       `json:"tool"`
	Color   uint32       `json:"color"`
	Width   float64      `json:"width"`
	Points  [][3]float64 `json:"points"`
	Gesture string       `json:"gesture,omitempty"`
	Page    int          `json:"page,omitempty"`
	Brush   *StudyBrush  `json:"brush,omitempty"`
}

// StudyDocument is a lecture-local vector document, not a Markdown note. See spec 0019.
type StudyDocument struct {
	BaseHash      string            `json:"base_hash,omitempty"`
	Version       int               `json:"version"`
	Revision      int64             `json:"revision"`
	Camera        StudyCamera       `json:"camera"`
	Layers        []StudyLayer      `json:"layers"`
	Objects       []StudyObject     `json:"objects"`
	Strokes       []StudyStroke     `json:"strokes"`
	Connections   []StudyConnection `json:"connections,omitempty"`
	DeskDecisions []DeskDecision    `json:"desk_decisions,omitempty"`
	AppliedRuns   []string          `json:"applied_runs,omitempty"`
	// PluginObjects are what plugins put on the canvas, in the shared
	// CanvasObject contract (docs/specs/0032-ui-extension-protocol.md). They
	// need version 5, so an app that cannot show them refuses the document
	// instead of dropping them on save.
	PluginObjects []pluginfabric.CanvasObject `json:"plugin_objects,omitempty"`
}

func emptyStudy() StudyDocument {
	return StudyDocument{Version: 1, Camera: StudyCamera{X: 40, Y: 70, Z: 0.75}, Layers: []StudyLayer{{ID: "main", Name: "学习笔记", Visible: true}}, Objects: []StudyObject{{ID: "lecture", Type: "lecture", Layer: "main", X: 0, Y: 0, W: 880, H: 550, Title: "课程视频"}}, Strokes: []StudyStroke{}}
}
func studyID() string {
	b := make([]byte, 16)
	if _, e := rand.Read(b); e != nil {
		panic(e)
	}
	return hex.EncodeToString(b)
}
func finite(v float64) bool { return !math.IsNaN(v) && !math.IsInf(v, 0) && math.Abs(v) <= 1e9 }
func validStudyID(v string) bool {
	return len(v) > 0 && len(v) <= 100 && !strings.ContainsAny(v, "/\\\x00")
}

func isStudyDir(rel string) bool {
	return strings.HasPrefix(rel, "courses/") || strings.HasPrefix(rel, "notebooks/")
}

// checkedStudyDir rejects symlinks, including those that remain inside the root.
func checkedStudyDir(root *os.Root, rel string, create bool) error {
	if !isStudyDir(rel) {
		return ErrStudyInvalid
	}
	return checkedLibraryDir(root, rel, create)
}

func (l *Library) studyRoot(ctx context.Context, id string) (*os.Root, string, error) {
	if InNotebook(ctx, id) {
		return l.notebookRoot(id)
	}
	lec, e := l.Store.Lecture(ctx, id)
	if e != nil {
		return nil, "", e
	}
	root, e := os.OpenRoot(l.Root)
	if e != nil {
		return nil, "", e
	}
	fail := func(e error) (*os.Root, string, error) { root.Close(); return nil, "", e }
	if lec.Dir != "" {
		if e = checkedStudyDir(root, lec.Dir, true); e != nil {
			return fail(e)
		}
		if _, e = root.Lstat(lec.Dir + "/lecture.json"); !os.IsNotExist(e) {
			if e != nil {
				return fail(e)
			}
			return root, lec.Dir, nil
		}
	}
	dir, e := l.ensureStudyLectureDir(ctx, root, id)
	if e != nil {
		return fail(e)
	}
	return root, dir, nil
}

// First use and library downloads must agree on which directory owns a lecture.
// This follows the studyMu -> mirrorMu order used by ApplySyncFiles.
func (l *Library) ensureStudyLectureDir(ctx context.Context, root *os.Root, id string) (string, error) {
	l.mirrorMu.Lock()
	defer l.mirrorMu.Unlock()
	if err := l.recoverMirrors(ctx); err != nil {
		return "", err
	}
	lec, err := l.Store.Lecture(ctx, id)
	if err != nil {
		return "", err
	}
	if lec.Dir != "" {
		if err := checkedStudyDir(root, lec.Dir, true); err != nil {
			return "", err
		}
		// An unfinished download may have registered its directory without a manifest.
		if _, err := root.Lstat(lec.Dir + "/lecture.json"); os.IsNotExist(err) {
			return lec.Dir, l.writeLectureJSONLocked(ctx, id)
		} else {
			return lec.Dir, err
		}
	}
	c, err := l.Store.Course(ctx, lec.CourseID)
	if err != nil {
		return "", err
	}
	if c.Dir == "" {
		c.Dir = "courses/" + l.courseDirName(c) + "-" + fmt.Sprintf("%x", sha256.Sum256([]byte(c.ID)))[:12]
		if err := checkedStudyDir(root, c.Dir, true); err != nil {
			return "", err
		}
		manifest := struct {
			store.Course
			Schema string `json:"schema"`
		}{Course: c, Schema: "coursive/course@1"}
		if err := seedStudyManifest(root, c.Dir+"/course.json", c.ID, manifest); err != nil {
			return "", err
		}
		if err := l.Store.SetCourseDir(ctx, c.ID, c.Dir); err != nil {
			return "", err
		}
	}
	lec.Dir = c.Dir + "/" + l.lectureDirName(lec) + "-" + fmt.Sprintf("%x", sha256.Sum256([]byte(lec.ID)))[:12]
	if err := checkedStudyDir(root, lec.Dir, true); err != nil {
		return "", err
	}
	if err := seedStudyManifest(root, lec.Dir+"/lecture.json", id, newLectureManifest(c, lec, nil)); err != nil {
		return "", err
	}
	return lec.Dir, l.Store.SetLectureDir(ctx, id, lec.Dir)
}

// First-use manifests keep a streamed lecture discoverable when the SQLite index is rebuilt.
func seedStudyManifest(root *os.Root, rel, id string, record any) error {
	if st, statErr := root.Lstat(rel); statErr == nil {
		if !st.Mode().IsRegular() {
			return ErrStudyInvalid
		}
		f, e := root.Open(rel)
		if e != nil {
			return e
		}
		defer f.Close()
		var old struct {
			ID string `json:"id"`
		}
		if e := json.NewDecoder(io.LimitReader(f, 1<<20)).Decode(&old); e != nil || old.ID != id {
			return ErrStudyInvalid
		}
		return nil
	} else if !os.IsNotExist(statErr) {
		return statErr
	}
	b, e := json.Marshal(record)
	if e != nil {
		return e
	}
	return filecommit.PrivateBytes(root, rel, b)
}

// legacyStudyFile is the single document that releases before the split file
// set wrote. A canvas without a split file set opens from it; the first save
// publishes the split set from that content and leaves the file in place.
const legacyStudyFile = "study-canvas.json"

func readStudy(root *os.Root, dir string) (StudyDocument, error) {
	board, err := root.OpenRoot(dir)
	if err != nil {
		return StudyDocument{}, err
	}
	defer board.Close()
	var raw []byte
	token := ""
	if _, err = board.Lstat(canvasfiles.Directory); errors.Is(err, os.ErrNotExist) {
		if raw, err = readLegacyStudy(board); err != nil || raw == nil {
			return emptyStudy(), err
		}
	} else {
		view, err := canvasfiles.Current(board)
		if errors.Is(err, os.ErrNotExist) {
			return emptyStudy(), nil
		}
		if errors.Is(err, canvasfiles.ErrIncomplete) || err == nil && view.Document == nil {
			return StudyDocument{}, errors.Join(ErrStudyConflict, canvasfiles.ErrIncomplete)
		}
		if err != nil {
			return StudyDocument{}, err
		}
		raw, token = view.Document, view.Token
	}
	var d StudyDocument
	if err := json.Unmarshal(raw, &d); err != nil {
		return d, fmt.Errorf("画布文件无法读取：%w", err)
	}
	d.Camera = emptyStudy().Camera
	if strings.HasPrefix(dir, "notebooks/") {
		d.Camera.Z = 1
	}
	d.BaseHash = token
	return d, nil
}

// readLegacyStudy returns nil when the board has no legacy document.
func readLegacyStudy(board *os.Root) ([]byte, error) {
	st, err := board.Lstat(legacyStudyFile)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	if !st.Mode().IsRegular() {
		return nil, ErrStudyInvalid
	}
	f, err := board.Open(legacyStudyFile)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	b, err := io.ReadAll(io.LimitReader(f, StudyDocumentLimit+1))
	if err != nil {
		return nil, err
	}
	if len(b) > StudyDocumentLimit {
		return nil, ErrStudyLimit
	}
	return b, nil
}
func (l *Library) StudyCanvas(ctx context.Context, id string) (StudyDocument, error) {
	if InNotebook(ctx, id) {
		return l.NotebookCanvas(ctx, id, nil)
	}
	l.studyMu.Lock()
	defer l.studyMu.Unlock()
	r, dir, e := l.studyRoot(ctx, id)
	if e != nil {
		return StudyDocument{}, e
	}
	defer r.Close()
	return readStudy(r, dir)
}

const maxStudyObjects = 2000
const maxStudyStrokes = 30000

const studyPositionLockFormat = 8
const deskDecisionFormat = 9

func validateStudy(d StudyDocument, root *os.Root, dir string, standalone bool) error {
	invalid := func(s string) error { return fmt.Errorf("%w：%s", ErrStudyInvalid, s) }
	if len(d.AppliedRuns) > 256 {
		return ErrStudyLimit
	}
	for _, id := range d.AppliedRuns {
		if !validStudyID(id) {
			return ErrStudyInvalid
		}
	}
	if (d.Version < 1 || d.Version > deskDecisionFormat) || d.Revision < 0 {
		return invalid("版本")
	}
	if len(d.Layers) < 1 || len(d.Layers) > 32 || len(d.Objects) > maxStudyObjects || len(d.Strokes) > maxStudyStrokes {
		return ErrStudyLimit
	}
	layers := map[string]bool{}
	ids := map[string]bool{}
	objects := map[string]bool{}
	lectures := 0
	for _, a := range d.Layers {
		if !validStudyID(a.ID) || layers[a.ID] || len(a.Name) > 240 {
			return invalid("图层")
		}
		layers[a.ID] = true
	}
	asset := func(p string, localCache bool) bool {
		if p == "" {
			return true
		}
		if !canvasfiles.PortablePath(p) || (!strings.HasPrefix(p, dir+"/study-assets/") && !(localCache && strings.HasPrefix(p, dir+"/.study-cache/"))) {
			return false
		}
		if err := checkedStudyDir(root, path.Dir(p), false); err != nil {
			return errors.Is(err, os.ErrNotExist)
		}
		st, err := root.Lstat(p)
		return errors.Is(err, os.ErrNotExist) || err == nil && st.Mode().IsRegular()
	}
	for _, a := range d.Objects {
		if a.Format != "" && (a.Type != "text" || (a.Format != "text" && a.Format != "markdown")) {
			return invalid("卡片文字格式")
		}
		if a.PositionLocked && d.Version < studyPositionLockFormat {
			return invalid("卡片位置锁定需要画布格式 8")
		}
		if a.ContentScale != 0 && (d.Version < 7 || !finite(a.ContentScale) || a.ContentScale < 0.05 || a.ContentScale > 20) {
			return invalid("卡片比例或画布版本")
		}
		if a.QuarterTurns < 0 || a.QuarterTurns > 3 || (a.QuarterTurns != 0 && (d.Version < 4 || (d.Version < 6 && a.Type != "image"))) || !finite(a.Rotation) || math.Abs(a.Rotation) > math.Pi || (a.Rotation != 0 && d.Version < 6) {
			return invalid("旋转角度或画布版本")
		}
		if a.PDFColumn != "" && !validStudyID(a.PDFColumn) {
			return invalid("PDF 列标识")
		}
		if a.Transcript != nil && (!(a.Type == "text" && a.Generation == "transcript" && a.Transcript.Provider != "" || a.Type == "note" && a.Transcript.Provider == "") || !a.Transcript.Valid()) {
			return invalid("字幕时间轴")
		}
		if !a.SRS.Valid() {
			return invalid("复习状态")
		}
		if a.OriginAnchor != nil && (a.Type != "text" || !a.OriginAnchor.valid()) {
			return ErrStudyInvalid
		}
		if a.Origin != nil && !a.Origin.valid() {
			return invalid("卡片来源")
		}
		if !validStudyID(a.ID) || ids[a.ID] || !layers[a.Layer] || !finite(a.X) || !finite(a.Y) || !finite(a.W) || !finite(a.H) || a.W < 24 || a.H < 24 || a.W > 100000 || a.H > 100000 || len(a.Title) > 960 || len(a.HeaderTitle) > 960 || len(a.Text) > 800000 || !utf8.ValidString(a.Text) || !asset(a.Path, a.Type == "pdfdoc") || !asset(a.Source, false) {
			return invalid("卡片或素材引用")
		}
		if a.Type == "conversation" && !validStudyID(a.ConversationID) {
			return invalid("对话标识")
		}
		if !finite(a.ExpandedH) || a.ExpandedH < 0 || a.ExpandedH > 100000 {
			return invalid("折叠高度")
		}
		switch a.Type {
		case "pdfdoc", "conversation", "lecture", "text", "image", "pdf", "video", "note", "explanation", "knowledge", "practice":
		default:
			return invalid("卡片类型")
		}
		if a.Page < 0 || a.PageCount < 0 || a.PageCount > 5000 || len(a.TextBoxes) > 20000 {
			return invalid("文档页码或文字位置")
		}
		if a.Type == "pdfdoc" && (!finite(a.PageAspect) || a.PageAspect <= 0 || a.Source == "" || a.Page < 1 || a.Page > a.PageCount) {
			return invalid("分页文档")
		}
		if (a.Type == "image" || a.Type == "pdf" || a.Type == "video") && a.Path == "" && !(a.Type == "video" && (a.OriginalPath != "" || (a.Generation == "desk-lecture" && validStudyID(a.DocumentID)))) {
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
		if !validStudyID(a.ID) || ids[a.ID] || !layers[a.Layer] || a.Width < 0.1 || a.Width > 200 || !finite(a.Width) || (a.Tool != "pen" && a.Tool != "highlighter") || len(a.Points) < 1 {
			return invalid("笔迹")
		}
		if a.Anchor != "" && !objects[a.Anchor] {
			return invalid("笔迹锚点")
		}
		if a.Gesture != "" && !validStudyID(a.Gesture) {
			return invalid("笔画标识")
		}
		if a.Brush != nil {
			b := a.Brush
			if !finite(b.Opacity) || b.Opacity < .05 || b.Opacity > 1 || !finite(b.Pressure) || b.Pressure < 0 || b.Pressure > 1 || !finite(b.Smoothing) || b.Smoothing < 0 || b.Smoothing > 1 {
				return invalid("笔刷设置")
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
	if len(d.Objects)+len(d.PluginObjects) > maxStudyObjects {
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
		if !validStudyID(c.ID) || ids[c.ID] || !objects[c.From] || !objects[c.To] || c.From == c.To || len(c.Label) > 960 {
			return invalid("知识关联")
		}
		if !validEdge(c.FromEdge) || !validEdge(c.ToEdge) || (c.FromEdge == "") != (c.ToEdge == "") {
			return invalid("连线端点")
		}
		ids[c.ID] = true
	}
	return nil
}
func (l *Library) SaveStudyCanvas(ctx context.Context, id string, d StudyDocument) (StudyDocument, error) {
	l.studyMu.Lock()
	defer l.studyMu.Unlock()
	r, dir, e := l.studyRoot(ctx, id)
	if e != nil {
		return d, e
	}
	defer r.Close()
	return l.saveStudy(ctx, r, dir, id, d)
}

func (l *Library) saveStudy(ctx context.Context, r *os.Root, dir, id string, d StudyDocument) (StudyDocument, error) {
	return l.saveStudyDecision(ctx, r, dir, id, d, nil)
}

func (l *Library) saveStudyDecision(ctx context.Context, r *os.Root, dir, id string, d StudyDocument, decision *DeskDecision, patches ...canvasfiles.DeskPatch) (StudyDocument, error) {
	old, e := readStudy(r, dir)
	if e != nil {
		return d, e
	}
	if old.Revision != d.Revision || d.BaseHash != "" && d.BaseHash != old.BaseHash {
		return d, ErrStudyConflict
	}
	// Decisions are daemon-owned. Ordinary card edits cannot erase or forge receipts.
	d.DeskDecisions = old.DeskDecisions
	if decision != nil {
		d.Version = max(d.Version, deskDecisionFormat)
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
	for _, object := range d.Objects {
		if id == "" {
			switch object.Type {
			case "text", "pdf", "pdfdoc", "image", "video", "conversation":
			case "practice":
				if object.Generation != "desk-quiz" || !validStudyID(object.DocumentID) {
					return d, ErrStudyInvalid
				}
			default:
				return d, ErrStudyInvalid
			}
			if object.OriginalPath != "" || object.SourceLectureID != "" || object.Generation == "linked-note" {
				return d, ErrStudyInvalid
			}
			for _, a := range object.Sources {
				if (a.WorkspaceID != "" && a.WorkspaceID != path.Base(dir)) || a.SourceLectureID != "" || a.OriginalPath != "" {
					return d, ErrStudyInvalid
				}
			}
		}
		if object.Type == "video" && object.OriginalPath != "" && object.Path == "" {
			f, err := l.StudyCourseSource(ctx, id, object.OriginalPath)
			if err != nil && !errors.Is(err, os.ErrNotExist) {
				return d, err
			}
			if f != nil {
				f.Close()
			}
		}
	}
	if e = validateStudy(d, r, dir, id == ""); e != nil {
		return d, e
	}
	if old.Version > d.Version {
		return d, ErrStudyInvalid
	}
	if d.Version < studyPositionLockFormat {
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
	if l.PublishInk != nil {
		scope := "lec:" + id
		if id == "" {
			scope = "nb:" + path.Base(dir)
		}
		if delta := inkChanges(old, d); len(delta) > 0 {
			l.PublishInk(studyHash(scope), delta)
		}
	}
	return d, nil
}

type StudyImport struct {
	Objects []StudyObject `json:"objects"`
}

// ImportStudyAsset converts in a private temporary directory and publishes the entire asset set with one rename.
func (l *Library) ImportStudyAsset(ctx context.Context, id, name string, reader io.Reader) (StudyImport, error) {
	return l.importStudyAsset(ctx, id, name, reader, false, false)
}
func (l *Library) ImportStudyModule(ctx context.Context, id, name string, reader io.Reader) (StudyImport, error) {
	return l.importStudyAsset(ctx, id, name, reader, true, false)
}
func (l *Library) ImportNotebookAsset(ctx context.Context, id, name string, reader io.Reader, paged bool) (StudyImport, error) {
	return l.importStudyAsset(ctx, id, name, reader, paged, true)
}
func (l *Library) importStudyAsset(ctx context.Context, id, name string, reader io.Reader, paged, standalone bool) (StudyImport, error) {
	l.studyMu.Lock()
	var r *os.Root
	var dir string
	var e error
	if standalone {
		r, dir, e = l.notebookRoot(id)
	} else {
		r, dir, e = l.studyRoot(ctx, id)
	}
	l.studyMu.Unlock()
	if e != nil {
		return StudyImport{}, e
	}
	defer r.Close()
	return l.importStudyAssetAt(ctx, r, dir, name, reader, paged, nil)
}

// A draft records only newly published, private batches for rollback by its owning decision.
func (l *Library) importStudyAssetAt(ctx context.Context, r *os.Root, dir, name string, reader io.Reader, paged bool, created *[]string) (StudyImport, error) {
	var out StudyImport
	ext := strings.ToLower(filepath.Ext(name))
	kind := ""
	switch ext {
	case ".png", ".jpg", ".jpeg", ".webp", ".gif":
		kind = "image"
	case ".pdf":
		kind = "pdf"
	case ".txt", ".md", ".markdown", ".vtt", ".srt":
		kind = "text"
	case ".doc", ".docx", ".ppt", ".pptx":
		kind = "office"
	case ".mp4", ".mov", ".m4v", ".webm", ".mkv", ".m4a", ".wav", ".ogg", ".mp3":
		kind = "video"
	default:
		kind = "file"
		if len(ext) > 20 || strings.Trim(ext, ".abcdefghijklmnopqrstuvwxyz0123456789_+-") != "" || ext == "." {
			ext = ".bin"
		}
	}
	if kind == "office" {
		return l.importOriginal(ctx, r, dir, name, ext, "text", reader, created)
	}
	if kind == "video" || kind == "file" {
		return l.importOriginal(ctx, r, dir, name, ext, kind, reader, created)
	}
	temp, e := os.MkdirTemp("", "coursive-study-import-")
	if e != nil {
		return out, e
	}
	defer os.RemoveAll(temp)
	source := filepath.Join(temp, "source"+ext)
	f, e := os.OpenFile(source, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if e != nil {
		return out, e
	}
	n, e := io.Copy(f, io.LimitReader(reader, StudyAssetLimit+1))
	ce := f.Close()
	if e == nil {
		e = ce
	}
	if e != nil {
		return out, e
	}
	if n > StudyAssetLimit {
		return out, ErrStudyLimit
	}
	if n == 0 {
		return out, fmt.Errorf("%w：空文件", ErrStudyInvalid)
	}
	object := StudyObject{ID: studyID(), Type: kind, Layer: "main", W: 600, H: 440, Title: Sanitize(name, "素材")}
	switch kind {
	case "text":
		b, e := os.ReadFile(source)
		if e != nil {
			return out, e
		}
		if len(b) > 800000 {
			return out, ErrStudyLimit
		}
		if !utf8.Valid(b) {
			return out, fmt.Errorf("%w：文字文件须为 UTF-8", ErrStudyInvalid)
		}
		object.Text = string(b)
		if ext == ".md" || ext == ".markdown" || longReadingText(object.Text) {
			object.W, object.H = 600, 850
		}
		out.Objects = []StudyObject{object}
	case "pdf":
		if paged {
			page, e := l.renderPage(ctx, source, temp, 1)
			if e != nil {
				return out, e
			}
			object.PageAspect = float64(page.Width) / float64(page.Height)
			object.Type = "pdfdoc"
			object.Path = page.File
			object.Text = page.Text
			object.Page = 1
			object.PageCount = page.Count
			object.TextBoxes = page.Boxes
			object.W = 600
			object.H = 600*float64(page.Height)/float64(page.Width) + 86
			out.Objects = []StudyObject{object}
			break
		}
		if e = l.renderPDF(ctx, source, temp); e != nil {
			return out, e
		}
		b, e := os.ReadFile(filepath.Join(temp, "pages.json"))
		if e != nil {
			return out, e
		}
		var pages []struct {
			File   string `json:"file"`
			Width  int    `json:"width"`
			Height int    `json:"height"`
			Text   string `json:"text"`
		}
		if e = json.Unmarshal(b, &pages); e != nil {
			return out, e
		}
		if len(pages) < 1 || len(pages) > 100 {
			return out, ErrStudyLimit
		}
		for i, p := range pages {
			if path.Base(p.File) != p.File || !strings.HasSuffix(p.File, ".png") || p.Width < 1 || p.Height < 1 || int64(p.Width)*int64(p.Height) > 2100000 || len(p.Text) > 800000 {
				return out, ErrStudyLimit
			}
			a := object
			a.ID = studyID()
			a.Path = p.File
			a.Title = fmt.Sprintf("%s · %d", object.Title, i+1)
			a.W = 600
			a.H = 600 * float64(p.Height) / float64(p.Width)
			a.Text = p.Text
			a.Page = i + 1
			a.Y = float64(i) * (a.H + 50)
			out.Objects = append(out.Objects, a)
		}
	case "image":
		object.W, object.H = imageReadingSize(source)
		object.Path = "source" + ext
		out.Objects = []StudyObject{object}
	}
	if e = checkedStudyDir(r, dir+"/study-assets", true); e != nil {
		return out, e
	}
	batch := studyID()
	stage := dir + "/study-assets/." + batch
	dest := dir + "/study-assets/" + batch
	if e = r.Mkdir(stage, 0700); e != nil {
		return out, e
	}
	defer r.RemoveAll(stage)
	entries, e := os.ReadDir(temp)
	if e != nil {
		return out, e
	}
	var total int64
	for _, en := range entries {
		if en.IsDir() || en.Type()&os.ModeSymlink != 0 {
			return out, ErrStudyInvalid
		}
		if en.Name() == "pages.json" || paged && kind == "pdf" && en.Name() != "source"+ext {
			continue
		}
		s, e := en.Info()
		if e != nil {
			return out, e
		}
		total += s.Size()
		if total > 400<<20 {
			return out, ErrStudyLimit
		}
		src, e := os.Open(filepath.Join(temp, en.Name()))
		if e != nil {
			return out, e
		}
		dst, e := r.OpenFile(stage+"/"+en.Name(), os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
		if e != nil {
			src.Close()
			return out, e
		}
		_, e = io.Copy(dst, src)
		src.Close()
		ce = dst.Close()
		if e == nil {
			e = ce
		}
		if e != nil {
			return out, e
		}
	}
	if e = ctx.Err(); e != nil {
		return out, e
	}
	if e = r.Rename(stage, dest); e != nil {
		return out, e
	}
	if created != nil {
		*created = append(*created, dest)
	}
	for i := range out.Objects {
		if paged && kind == "pdf" {
			card := &out.Objects[i]
			if err := checkedStudyDir(r, studyPDFCacheDir(dir, dest+"/source"+ext), true); err != nil {
				return out, err
			}
			if created != nil {
				*created = append(*created, studyPDFCacheDir(dir, dest+"/source"+ext))
			}
			b, err := os.ReadFile(filepath.Join(temp, card.Path))
			if err != nil {
				return out, err
			}
			card.Path = studyPDFCacheDir(dir, dest+"/source"+ext) + "/" + card.Path
			if err = filecommit.PrivateBytes(r, card.Path, b); err != nil {
				return out, err
			}
		} else if out.Objects[i].Path != "" {
			out.Objects[i].Path = dest + "/" + out.Objects[i].Path
		}
		out.Objects[i].Source = dest + "/source" + ext
		out.Objects[i].DocumentID = batch
	}
	return out, nil
}

func (l *Library) StudySource(ctx context.Context, id, rel string) (*os.File, error) {
	l.studyMu.Lock()
	defer l.studyMu.Unlock()
	r, dir, e := l.studyRoot(ctx, id)
	if e != nil {
		return nil, e
	}
	defer r.Close()
	return openStudySource(r, dir, rel)
}

func openStudySource(r *os.Root, dir, rel string) (*os.File, error) {
	if !canvasfiles.PortablePath(rel) || !strings.HasPrefix(rel, dir+"/") {
		return nil, ErrStudyInvalid
	}
	if err := checkedStudyDir(r, path.Dir(rel), false); err != nil {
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

func (l *Library) ApplySyncFiles(fn func() error) error {
	l.studyMu.Lock()
	defer l.studyMu.Unlock()
	l.mirrorMu.Lock()
	defer l.mirrorMu.Unlock()
	return fn()
}

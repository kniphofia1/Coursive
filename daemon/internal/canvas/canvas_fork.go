package canvas

import (
	"context"
	"fmt"
	"net/url"
	"os"
	"path"
	"slices"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvasfiles"
	"github.com/walkerkiller/coursive/daemon/internal/portable"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

// StudyOrigin names the card a fork was copied from, at the source canvas's
// revision when it was copied.
type StudyOrigin struct {
	CanvasID string `json:"canvas_id"`
	CardID   string `json:"card_id"`
	Revision int64  `json:"revision"`
	ForkedAt int64  `json:"forked_at"`
}

func (o StudyOrigin) valid() bool {
	return o.CanvasID != "" && len(o.CanvasID) <= 1024 && ValidStudyID(o.CardID) && o.Revision >= 0 && o.ForkedAt >= 0
}

// ForkedCard is a copy ready to be placed: the card with its own files and
// the ink written on it, both at the source position.
type ForkedCard struct {
	Objects []StudyObject `json:"objects"`
	Strokes []StudyStroke `json:"strokes"`
}

// flattenCard keeps a card's readable text and nothing that needs its type.
func FlattenCard(c *StudyObject) {
	if c.Text == "" {
		c.Text = StudyText(*c)
	}
	if c.Text == "" {
		c.Text = c.Title
	}
	c.Type, c.Blocks, c.Responses = "text", nil, nil
}

func lectureLink(title, lecture string) string {
	if title == "" {
		title = "课程视频"
	}
	return fmt.Sprintf("[%s](coursive://lecture/%s)", strings.NewReplacer("[", "\\[", "]", "\\]").Replace(title), url.PathEscape(lecture))
}

type forkFile struct{ from, to string }

// ForkCard copies a card from another canvas into dst's files. The caller
// places the result and saves it with its own edits. A discussion becomes
// its transcript, a recording from the course becomes a link to its lecture,
// and in a notebook, notes linked from the library become their text.
func (l *Service) ForkCard(ctx context.Context, dstID, srcID, cardID string) (ForkedCard, error) {
	var out ForkedCard
	if !ValidStudyID(cardID) {
		return out, ErrStudyInvalid
	}
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return out, err
	}
	defer root.Close()
	card, strokes, files, dst, err := l.prepareFork(ctx, root, dstID, srcID, cardID)
	if err != nil {
		return out, err
	}
	if err = l.finishFork(ctx, root, dstID, srcID, dst, &card, files, map[string]string{}); err != nil {
		return out, err
	}
	card.SectionID = ""
	out.Objects, out.Strokes = []StudyObject{card}, strokes
	return out, nil
}

func (l *Service) finishFork(ctx context.Context, root *os.Root, dstID, srcID, dst string, card *StudyObject, files []forkFile, copied map[string]string) error {
	g := l.Native.Snapshot()
	from, to := g.Canvases[srcID], g.Canvases[dstID]

	for _, p := range []*string{&card.Path, &card.Source} {
		if !strings.HasPrefix(*p, "materials/") {
			continue
		}
		m, e := g.ResolveMaterial(from.ID, *p)
		if e != nil {
			return e
		}
		if from.SpaceID == to.SpaceID {
			continue
		}
		if next, ok := copied[*p]; ok {
			file, e := l.Native.Snapshot().ResolveMaterial(to.ID, next)
			if e != nil {
				return e
			}
			card.DocumentID = file.ID
			*p = next
			continue
		}
		space := g.Spaces[to.SpaceID]
		stage := space.Dir() + "/.incoming/" + StudyID()
		defer vault.At(root).RemoveAll(stage)
		if e = vault.Stage(ctx, root, g.Spaces[from.SpaceID].Dir()+"/"+m.Path, root, stage+"/source", portable.IsVideoFile(m.Path)); e != nil {
			return e
		}
		next, e := l.Native.AdoptMaterial(ctx, root, to.SpaceID, stage+"/source", path.Base(m.Path), m.Hash)
		if e != nil {
			return e
		}
		copied[*p] = next.Path
		*p = next.Path
		card.DocumentID = next.ID
	}
	if len(files) > 0 {
		if err := copyForkFiles(ctx, root, dst, files); err != nil {
			return err
		}
	}
	return nil
}

func (l *Service) prepareFork(ctx context.Context, root *os.Root, dstID, srcID, cardID string) (StudyObject, []StudyStroke, []forkFile, string, error) {
	var card StudyObject
	defer l.Entities.Acquire(l.boardKey(dstID), l.boardKey(srcID))()
	fail := func(err error) (StudyObject, []StudyStroke, []forkFile, string, error) {
		return card, nil, nil, "", err
	}
	dst, err := l.CanvasRefLocked(ctx, root, dstID)
	if err != nil {
		return fail(err)
	}
	src, err := l.CanvasRefLocked(ctx, root, srcID)
	if err != nil {
		return fail(err)
	}
	if src.id == dst.id {
		return fail(ErrStudyInvalid)
	}
	d, err := ReadStudy(root, src.Dir)
	if err != nil {
		return fail(err)
	}
	i := slices.IndexFunc(d.Objects, func(o StudyObject) bool { return o.ID == cardID })
	if i < 0 {
		return fail(os.ErrNotExist)
	}
	card, files, err := l.prepareCard(ctx, root, src, dst, d.Objects[i], d.Revision)
	if err != nil {
		return fail(err)
	}
	remapReadingMarks(&card, dst.id)
	var strokes []StudyStroke
	gestures := map[string]string{}
	for _, s := range d.Strokes {
		if s.Anchor != cardID {
			continue
		}
		s.ID, s.Anchor, s.Points = StudyID(), card.ID, slices.Clone(s.Points)
		if s.Gesture != "" {
			if gestures[s.Gesture] == "" {
				gestures[s.Gesture] = StudyID()
			}
			s.Gesture = gestures[s.Gesture]
		}
		strokes = append(strokes, s)
	}
	return card, strokes, files, dst.Dir, nil
}

func (l *Service) prepareCard(ctx context.Context, root *os.Root, src, dst canvasRef, card StudyObject, revision int64) (StudyObject, []forkFile, error) {
	cardID := card.ID
	notebook := dst.kind == "notebook"
	card.ID, card.PositionLocked = StudyID(), false
	card.Origin = &StudyOrigin{CanvasID: src.id, CardID: cardID, Revision: revision, ForkedAt: time.Now().Unix()}
	if card.Generation == "linked-note" && notebook || card.Generation == "lesson-note" {
		if card.DocumentID != "" {
			if n, err := l.Store.Note(ctx, card.DocumentID); err == nil {
				card.Text = n.Body
			}
		}
		card.Generation, card.DocumentID = "", ""
	}
	switch card.Type {
	case "lecture":
		card.Text = card.Title
		if src.kind == "lecture" {
			card.Text = lectureLink(card.Title, src.raw)
		}
		card.Path, card.Generation = "", "lecture-reference"
		FlattenCard(&card)
	case "conversation":
		_, dir, err := l.Native.Snapshot().Conversation(src.id, card.ConversationID)
		if err != nil {
			return card, nil, err
		}
		conv, err := ReadStudyConversation(root, dir+"/tree.json", card.ConversationID)
		if err != nil {
			return card, nil, err
		}
		var text strings.Builder
		for _, turn := range conv.Turns {
			fmt.Fprintf(&text, "### %s\n\n%s\n\n", strings.TrimSpace(turn.Question), strings.TrimSpace(turn.Answer))
		}
		card.Text, card.ConversationID, card.Generation = strings.TrimSpace(text.String()), "", ""
		FlattenCard(&card)
	case "note", "explanation", "knowledge", "practice":
		if notebook && !(card.Type == "practice" && card.Generation == "desk-quiz") {
			FlattenCard(&card)
		}
	}
	if card.Type == "video" && card.Path == "" && card.OriginalPath != "" {
		lecture := card.SourceLectureID
		if lecture == "" && src.kind == "lecture" {
			lecture = src.raw
		}
		card.Text = card.Title
		if lecture != "" {
			card.Text = lectureLink(card.Title, lecture)
		}
		card.Generation = "lecture-reference"
		FlattenCard(&card)
	}
	// Files are copied into a folder of their own; anything else the card
	// names stays with the source canvas.
	batch := StudyID()
	folder := dst.Dir + "/study-assets/" + batch
	var files []forkFile
	copied := map[string]string{}
	copyAs := func(rel, to string) string {
		if prior, ok := copied[rel]; ok {
			return prior
		}
		copied[rel] = to
		files = append(files, forkFile{rel, to})
		return to
	}
	own := func(rel string) string {
		if strings.HasPrefix(rel, "materials/") && canvasfiles.PortablePath(rel) {
			return rel
		}
		tail, ok := strings.CutPrefix(rel, src.Dir+"/study-assets/")
		if !ok || !canvasfiles.PortablePath(rel) {
			return ""
		}
		if prior, ok := copied[rel]; ok {
			return prior
		}
		name := path.Base(tail)
		if slices.ContainsFunc(files, func(f forkFile) bool { return path.Base(f.to) == name }) {
			name = fmt.Sprintf("%d-%s", len(files), name)
		}
		return copyAs(rel, folder+"/"+name)
	}
	// A document page's picture is a local cache and is drawn again.
	card.Path, card.Source = own(card.Path), own(card.Source)
	switch {
	case (card.Type == "image" || card.Type == "pdf" || card.Type == "video") && card.Path == "", card.Type == "pdfdoc" && card.Source == "":
		card.Path, card.Source = "", ""
		FlattenCard(&card)
	}
	card.PDFColumn, card.SourceLectureID, card.OriginalPath, card.Sources = "", "", "", nil
	return card, files, nil
}

// copyForkFiles publishes the copied files together.
func copyForkFiles(ctx context.Context, root *os.Root, dir string, files []forkFile) error {
	if err := CheckedStudyDir(root, dir+"/study-assets", true); err != nil {
		return err
	}
	folder := path.Dir(files[0].to)
	stage := path.Dir(folder) + "/." + path.Base(folder)
	if err := vault.At(root).Mkdir(stage, 0o700); err != nil {
		return err
	}
	defer vault.At(root).RemoveAll(stage)
	for _, f := range files {
		if err := ctx.Err(); err != nil {
			return err
		}
		if err := copyCanvasFile(ctx, root, f.from, stage+"/"+path.Base(f.to)); err != nil {
			return err
		}
	}
	return vault.At(root).Rename(stage, folder)
}

func copyCanvasFile(ctx context.Context, root *os.Root, from, to string) error {
	if err := CheckedStudyDir(root, path.Dir(from), false); err != nil {
		return err
	}
	st, err := root.Lstat(from)
	if err != nil {
		return err
	}
	if !st.Mode().IsRegular() || st.Size() > StudyUploadLimit(from) {
		return ErrStudyInvalid
	}
	return vault.Stage(ctx, root, from, root, to, portable.IsVideoFile(from))
}

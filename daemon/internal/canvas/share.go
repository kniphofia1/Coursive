package canvas

import (
	"context"
	"os"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/canvasbundle"
	"github.com/walkerkiller/coursive/daemon/internal/portable"
)

const (
	ShareResults   = canvasbundle.Share
	PrivateCopy    = canvasbundle.Private
	OfflineArchive = canvasbundle.Archive
)

// A portable identity may have both a source and a local fingerprint.
// Never serialize a resolved address, cookies or the sender's file path.
func (l *Service) identifyVideo(ctx context.Context, root *os.Root, ref canvasRef, c *StudyObject) error {
	if c.MediaRef != nil {
		return nil
	}
	if t := c.Transcript; t != nil && t.Provider != "" {
		m := MediaRef{Kind: "provider", Provider: t.Provider, ID: t.MediaRef, SHA256: t.VideoDigest}
		if m.Valid() {
			c.MediaRef = &m
		}
	}
	if c.Type != "video" && c.Type != "lecture" {
		return nil
	}
	lecture := c.SourceLectureID
	if c.Type == "lecture" {
		lecture = ref.raw
	}
	if c.Generation == "desk-lecture" {
		lecture = c.DocumentID
	}
	if lecture != "" {
		if lec, e := l.Store.Lecture(ctx, lecture); e == nil {
			course, e := l.Store.Course(ctx, lec.CourseID)
			m := MediaRef{Kind: "provider", Provider: course.Source, ID: lecture}
			if e == nil && m.Valid() {
				c.MediaRef = &m
			}
		}
	}
	var f *os.File
	var e error
	switch {
	case strings.HasPrefix(c.Path, "materials/"):
		f, e = l.Native.Snapshot().OpenMaterial(root, ref.id, c.Path)
	case c.Path != "":
		f, e = OpenStudySource(root, ref.Dir, c.Path)
	case c.OriginalPath != "" && ref.kind == "lecture":
		f, e = l.StudyCourseSource(ctx, ref.raw, c.OriginalPath)
	case c.Type == "lecture":
		assets, _ := l.Store.Assets(ctx, ref.raw)
		for _, a := range assets {
			if a.Kind == "video" && portable.IsVideoFile(a.Path) {
				f, e = root.Open(a.Path)
				break
			}
		}
	}
	if e == nil && f != nil {
		defer f.Close()
		local, e := FingerprintVideo(ctx, f)
		if e != nil {
			return e
		}
		if c.MediaRef == nil {
			c.MediaRef = &local
		} else {
			c.MediaRef.SHA256, c.MediaRef.Sample, c.MediaRef.Size = local.SHA256, local.Sample, local.Size
		}
	}
	if c.MediaRef == nil {
		c.MediaRef = &MediaRef{Kind: "unresolved", ID: StudyHash(ref.id + "/" + c.ID)}
	}
	return nil
}

// Construct a new allow-listed document. Do not walk the asset tree, history,
// memory or conversations at all in the default sharing mode.
func (l *Service) shareResults(ctx context.Context, root *os.Root, ref canvasRef, d StudyDocument) (StudyDocument, error) {
	out := StudyDocument{Version: d.Version, Camera: d.Camera, Layers: d.Layers, Strokes: d.Strokes, Objects: []StudyObject{}}
	kept := map[string]bool{}
	for _, c := range d.Objects {
		if err := l.identifyVideo(ctx, root, ref, &c); err != nil {
			return out, err
		}
		clean := StudyObject{ID: c.ID, Layer: c.Layer, X: c.X, Y: c.Y, W: c.W, H: c.H, Rotation: c.Rotation, QuarterTurns: c.QuarterTurns, ContentScale: c.ContentScale}
		switch {
		case c.Type == "widget":
			clean.Type, clean.Title, clean.Text = "text", c.Title, portable.WidgetFallback(c.Format)
		case c.Type == "video" || c.Type == "lecture" || c.Generation == "transcript" && c.MediaRef != nil:
			clean.Type, clean.MediaRef = "video", c.MediaRef
		case c.Type == "note" || c.Type == "text" && c.Path == "" && c.Source == "" && (c.Generation == "" || c.Generation == "linked-note" || c.Generation == "lesson-note"):
			clean.Type, clean.Title, clean.Text = "text", c.Title, c.Text
			if c.Format == "markdown" {
				clean.Format = c.Format
			}
			if c.Generation == "linked-note" || c.Generation == "lesson-note" {
				if n, e := l.Store.Note(ctx, c.DocumentID); e == nil {
					clean.Text = n.Body
				}
			}
			if c.Transcript != nil {
				for _, cue := range c.Transcript.Cues {
					clean.Text = strings.ReplaceAll(clean.Text, cue.Text, "")
				}
			}
		default:
			continue
		}
		for _, a := range c.Sources {
			if a.Kind != "video" {
				continue
			}
			clean.Sources = append(clean.Sources, StudyAnchor{ID: a.ID, Kind: "video", ObjectID: a.ObjectID, TimeStartMs: a.TimeStartMs, TimeEndMs: a.TimeEndMs})
		}
		kept[c.ID] = true
		out.Objects = append(out.Objects, clean)
	}
	for i, s := range out.Strokes {
		if !kept[s.Anchor] {
			out.Strokes[i].Anchor = ""
			out.Strokes[i].Page = 0
		}
	}
	for _, link := range d.Connections {
		if kept[link.From] && kept[link.To] {
			out.Connections = append(out.Connections, link)
		}
	}
	return out, nil
}

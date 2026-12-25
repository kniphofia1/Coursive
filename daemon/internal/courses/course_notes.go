package courses

import (
	"context"
	"crypto/sha256"
	"fmt"
	"math"
	"os"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
)

func linkedNoteLayer(d canvas.StudyDocument) (string, error) {
	for _, layer := range d.Layers {
		if layer.Visible && !layer.Locked {
			return layer.ID, nil
		}
	}
	return "", canvas.ErrStudyConflict
}

// LinkCourseNote binds only an indexed note owned by the canvas's course.
func (l *Service) LinkCourseNote(ctx context.Context, courseID, lectureID, noteID string) (string, error) {
	le, err := l.Store.Lecture(ctx, lectureID)
	if err != nil {
		return "", err
	}
	n, err := l.Store.Note(ctx, noteID)
	if err != nil {
		return "", err
	}
	if le.CourseID != courseID || n.CourseID != courseID {
		return "", canvas.ErrStudyInvalid
	}
	sum := sha256.Sum256([]byte(n.ID))
	cardID := fmt.Sprintf("note-%x", sum[:16])
	l.Entities.Lock()
	defer l.Entities.Unlock()
	root, dir, err := l.StudyRoot(ctx, lectureID)
	if err != nil {
		return "", err
	}
	defer root.Close()
	d, err := canvas.ReadStudy(root, dir)
	if err != nil {
		return "", err
	}
	x, y := 940.0, 0.0
	for _, card := range d.Objects {
		if card.Type == "text" && card.Generation == "linked-note" && card.DocumentID == n.ID {
			return card.ID, nil
		}
		if card.ID == cardID {
			return "", canvas.ErrStudyConflict
		}
		if card.ID == "lecture" {
			y = card.Y
		}
		x = math.Max(x, card.X+math.Hypot(card.W, card.H)+48)
	}
	layer, err := linkedNoteLayer(d)
	if err != nil {
		return "", err
	}
	d.Objects = append(d.Objects, canvas.StudyObject{ID: cardID, Type: "text", Layer: layer,
		X: x, Y: y, W: 600, H: 620, Title: n.Title, DocumentID: n.ID, Generation: "linked-note"})
	_, err = l.SaveStudy(ctx, root, dir, lectureID, d)
	return cardID, err
}

// EnsureCourseFolder creates a single named folder inside the course intake.
func (l *Service) EnsureCourseFolder(ctx context.Context, courseID, name string) (string, error) {
	if strings.TrimSpace(name) != name || name == "" || name == "." || name == ".." || len(name) > 140 ||
		strings.HasPrefix(name, ".") || strings.HasSuffix(name, ".") || canvas.Sanitize(name, "") != name ||
		strings.ContainsAny(name, "/\\:\x00") {
		return "", canvas.ErrStudyInvalid
	}
	l.Commits.Lock()
	defer l.Commits.Unlock()
	c, err := l.Store.Course(ctx, courseID)
	if err != nil {
		return "", err
	}
	if c.Dir == "" {
		return "", canvas.ErrStudyInvalid
	}
	destination := c.Dir + "/" + CourseInbox + "/" + name
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return "", err
	}
	defer root.Close()
	if err := canvas.CheckedStudyDir(root, destination, true); err != nil {
		return "", err
	}
	return destination, nil
}

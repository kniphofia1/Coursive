package canvas

import (
	"crypto/rand"
	"encoding/hex"
	"path/filepath"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/portable"
)

func (l *Service) boardKey(id string) string {
	if l.Native != nil {
		g := l.Native.Snapshot()
		if source, ok := g.Source(g.Canvases[id]); ok {
			id = source.LectureID
		}
	}
	return "canvas/" + id
}

func (l *Service) Abs(rel string) string { return filepath.Join(l.Root, filepath.FromSlash(rel)) }

// Rel converts an absolute path inside the library to a slash path.
func (l *Service) Rel(abs string) string {
	r, err := filepath.Rel(l.Root, abs)
	if err != nil {
		return abs
	}
	return filepath.ToSlash(r)
}

func NewID() string {
	var b [6]byte
	rand.Read(b[:])
	return time.Now().Format("20060102") + "-" + hex.EncodeToString(b[:])
}

func OrDefault(s, d string) string {
	if s == "" {
		return d
	}
	return s
}

func Sanitize(s, fallback string) string { return portable.Sanitize(s, fallback) }

func UnixISO(t int64) string { return portable.UnixISO(t) }

func FmtClock(ms int64) string { return portable.Clock(ms) }

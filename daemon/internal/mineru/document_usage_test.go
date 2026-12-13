package mineru

import (
	"path/filepath"
	"testing"
	"time"
)

func TestDocumentPagesOutliveRecentHistory(t *testing.T) {
	p := filepath.Join(t.TempDir(), "settings")
	s := NewService(p, nil, nil)
	now := time.Now()
	for i := 0; i < 220; i++ {
		s.recordLocked(Use{At: now.AddDate(0, 0, -1).Unix(), Pages: 2, OK: true, Mode: "precise"})
	}
	for i := 0; i < 255; i++ {
		s.recordLocked(Use{At: now.Unix(), Pages: 1, OK: i > 0, Mode: "precise"})
	}
	s.recordLocked(Use{At: now.Unix(), Pages: 3, Mode: "flash", OK: true})
	s.saveLocked()
	restored := NewService(p, nil, nil)
	status := restored.Status()
	if status.TodayPages != 254 || status.TodayFiles != 255 || len(status.Recent) != 20 || len(restored.st.Uses) != 200 {
		t.Fatalf("unexpected daily totals: %d/%d", status.TodayPages, status.TodayFiles)
	}
}

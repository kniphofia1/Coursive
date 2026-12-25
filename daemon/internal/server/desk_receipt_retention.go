package server

import (
	"cmp"
	"context"
	"database/sql"
	"errors"
	"log/slog"
	"os"
	"slices"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

const deskReceiptLimit = 512
const deskReceiptWindow = 30 * 24 * time.Hour
const retirementPrefix = ".retiring-"

func retirementFile(group string) string {
	return retirementPrefix + digest([]byte(group))
}

type receiptFile struct {
	id       string
	modified time.Time
}
type receiptGroup struct {
	key       string
	latest    time.Time
	files     []string
	protected bool
}

// Called under bridge.mu before a new write, a history read or an undo.
// Looking at timestamps first avoids decoding snapshots on ordinary writes.
func (s *Server) maintainDeskReceipts(ctx context.Context, now time.Time, incoming, task string, limit int) error {
	root, err := s.receiptRoot()
	if err != nil {
		return err
	}
	defer root.Close()
	dir, err := root.Open(".")
	if err != nil {
		return err
	}
	defer dir.Close()
	entries, err := dir.ReadDir(-1)
	if err != nil {
		return err
	}
	files := make([]receiptFile, 0, len(entries))
	reserve := 0
	if incoming != "" {
		reserve = 1
	}
	cutoff := now.Add(-deskReceiptWindow)
	expired := false
	retirements := map[string]bool{}
	for _, entry := range entries {
		if strings.HasPrefix(entry.Name(), retirementPrefix) && len(entry.Name()) == len(retirementPrefix)+64 {
			retirements[entry.Name()] = true
			continue
		}
		id, ok := strings.CutSuffix(entry.Name(), ".json")
		if !ok || !receiptPattern.MatchString(id) {
			continue
		}
		st, err := entry.Info()
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		var modified time.Time
		if err == nil {
			modified = st.ModTime()
		}
		files = append(files, receiptFile{id, modified})
		expired = expired || modified.Before(cutoff)
		if id == incoming {
			reserve = 0
		}
	}
	count := len(files) + reserve
	if !expired && count <= limit && len(retirements) == 0 {
		return nil
	}
	target := limit
	if count > limit && limit >= 16 {
		target -= limit / 8
	}
	groups := map[string]*receiptGroup{}
	for _, file := range files {
		if err := ctx.Err(); err != nil {
			return err
		}
		rec, err := s.readReceiptFile(root, file.id)
		key := file.id
		if err == nil && rec.Group != "" {
			key = rec.Group
		}
		group := groups[key]
		if group == nil {
			group = &receiptGroup{key: key}
			groups[key] = group
		}
		group.files = append(group.files, file.id)
		if file.modified.After(group.latest) {
			group.latest = file.modified
		}
		if a := s.bridge.actions[strings.TrimPrefix(file.id, "receipt-")]; a != nil && a.State == "pending" {
			group.protected = true
		}
		if err == nil && rec.PendingTask != "" && rec.Result == nil && s.receiptHasPendingDraft(ctx, rec) {
			group.protected = true
		}
	}
	ordered := make([]*receiptGroup, 0, len(groups))
	for _, g := range groups {
		ordered = append(ordered, g)
	}
	slices.SortFunc(ordered, func(a, b *receiptGroup) int {
		if c := a.latest.Compare(b.latest); c != 0 {
			return c
		}
		return cmp.Compare(a.key, b.key)
	})
	for _, g := range ordered {
		old := g.latest.Before(cutoff)
		marker := retirementFile(g.key)
		retiring := retirements[marker]
		if !retiring && (g.protected || !old && (count <= target || g.key == task || slices.Contains(g.files, incoming))) {
			continue
		}
		if len(g.files) > 1 && !retiring {
			// Publish the whole-task decision before unlinking its first receipt.
			if err := filecommit.PrivateBytes(root, marker, nil); err != nil {
				return err
			}
			retirements[marker] = true
		}
		for _, id := range g.files {
			if err := root.Remove(id + ".json"); err != nil && !errors.Is(err, os.ErrNotExist) {
				slog.Warn("desk receipt retention could not remove file", "id", id)
				// Keep the marker until all remaining members can be retired.
				delete(retirements, marker)
				if id == incoming || task != "" && g.key == task {
					return err
				}
				continue
			}
			if id != incoming {
				count--
			}
		}
	}
	for marker := range retirements {
		if err := root.Remove(marker); err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
	}
	if count > limit && incoming != "" {
		return apiError{429, "任务回执已满，请先完成待处理的任务"}
	}
	return nil
}

func (s *Server) receiptHasPendingDraft(ctx context.Context, rec deskReceipt) bool {
	kind, id, err := s.Lib.Boards.ResolveCanvas(rec.Canvas)
	if err != nil {
		return false
	}
	ctx, err = deskCtx(ctx, kind, id)
	if err != nil {
		return false
	}
	pending, err := s.Lib.Boards.DeskDraftPending(ctx, id, rec.PendingTask)
	if err != nil {
		return !errors.Is(err, os.ErrNotExist) && !errors.Is(err, sql.ErrNoRows)
	}
	return pending
}

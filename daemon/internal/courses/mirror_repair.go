package courses

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path"
	"slices"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

// MirrorRepairPending lists the files the user needs to inspect before retrying.
type MirrorRepairPending struct {
	paths []string
}

func (e *MirrorRepairPending) Error() string {
	return "每行先列原路径，再列暂存路径（如有）。请保留暂存文件，并把占用原路径的版本移到资料库外，再运行「从文件重建索引」。\n\n" +
		strings.Join(e.paths, "\n")
}

// repairMirrorConflicts retries retained rollbacks under commits. Only the
// explicit repair action calls it. Sync and regular writes leave these alone.
func (l *Service) repairMirrorConflicts(ctx context.Context) error {
	dir, err := l.OpenMirrorJournal(false)
	if err != nil || dir == nil {
		return err
	}
	defer dir.Close()
	entries, err := fs.ReadDir(dir.FS(), ".")
	if err != nil {
		return err
	}
	var paths []string
	for _, entry := range entries {
		if err := ctx.Err(); err != nil {
			return err
		}
		name := entry.Name()
		if !strings.HasSuffix(name, ".conflict") {
			continue
		}
		pending, err := l.retryMirrorConflict(context.WithoutCancel(ctx), dir, name)
		if err != nil {
			return fmt.Errorf("mirror conflict %s: %w", name, err)
		}
		for _, item := range pending {
			label := fmt.Sprintf("%q", item.Path)
			if item.MoveTo != "" {
				label += fmt.Sprintf(" ↔ %q", item.MoveTo)
			}
			paths = append(paths, label)
		}
	}
	if len(paths) == 0 {
		return nil
	}
	slices.Sort(paths)
	return &MirrorRepairPending{paths: slices.Compact(paths)}
}

func (l *Service) retryMirrorConflict(ctx context.Context, dir *os.Root, name string) ([]JournalEntry, error) {
	j, err := readMirrorJournalFile(dir, name)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	batchName := courseBatchID.MatchString(j.BatchID) && name == j.BatchID+".conflict"
	if name != mirrorConflictName(j) && !batchName {
		return nil, canvas.ErrStudyInvalid
	}
	if j.CoursewareStage != "" {
		kind, err := coursewareStageFor(j)
		if err != nil {
			return nil, err
		}
		root, err := os.OpenRoot(l.Root)
		if err != nil {
			return nil, err
		}
		defer root.Close()
		lease, err := acquireArtifactLease(root, kind, path.Dir(j.CoursewareStage))
		if err != nil {
			return nil, err
		}
		if lease == nil {
			return j.Entries, nil
		}
		defer lease.Close()
		current, err := readMirrorJournalFile(dir, name)
		if errors.Is(err, os.ErrNotExist) {
			return nil, nil
		}
		if err != nil {
			return nil, err
		}
		if current.Token != j.Token || current.CoursewareStage != j.CoursewareStage {
			return nil, canvas.ErrStudyConflict
		}
		j = current
	}
	// Old conflict records include completed entries. An unhashed write
	// could not produce a retained conflict, so never replay one here.
	total := len(j.Entries)
	j.Entries = slices.DeleteFunc(j.Entries, func(e JournalEntry) bool {
		return e.MoveTo == "" && e.AfterHash == nil
	})
	pending, err := l.restoreJournalEntries(ctx, j, true)
	if err != nil {
		return nil, err
	}
	if len(pending) > 0 {
		if len(pending) != total {
			j.Entries = pending
			if err := WriteMirrorJournal(dir, name, j); err != nil {
				return nil, err
			}
		}
		return pending, nil
	}
	if j.CoursewareStage != "" {
		if err := l.DiscardCoursewareStage(j.CoursewareStage); err != nil {
			return nil, err
		}
	}
	if err := vault.At(dir).Remove(name); err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	if err := syncDirectory(dir.Open(".")); err != nil {
		return nil, err
	}
	return nil, l.Store.ForgetMirrorCommit(ctx, j.Token)
}

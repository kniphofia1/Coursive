// Package upgrade builds and verifies a private replacement for a library.
// Staging has no authority to rename, open for writing or delete its source.
package upgrade

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/upgrade/internal/legacy"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

const ledgerName = "migration/ledger.json"

type Progress func(stage string, done, total int)
type Ledger struct {
	Joined        []legacy.File   `json:"joinedOutputs,omitempty"`
	LibraryID     string          `json:"libraryId"`
	MappingDigest string          `json:"mappingDigest"`
	Inputs        []legacy.Target `json:"inputs"`
	Outputs       []legacy.File   `json:"outputs"`
	Counts        Counts          `json:"counts"`
	// Repairs describes the defects in the source that conversion fixed.
	Repairs []Repair `json:"repairs,omitempty"`
}

type Repair = legacy.Repair

func progress(p Progress, stage string, n, total int) {
	if p != nil {
		p(stage, n, total)
	}
}

func shadowPath(source, active string) (string, error) {
	parent, err := filepath.EvalSymlinks(filepath.Dir(active))
	if err != nil {
		return "", err
	}
	shadow, err := filepath.Abs(filepath.Join(parent, filepath.Base(active)+".migrating"))
	if err != nil {
		return "", err
	}
	original, err := filepath.EvalSymlinks(source)
	if err != nil {
		return "", err
	}
	original, err = filepath.Abs(original)
	if err != nil {
		return "", err
	}
	rel, e := filepath.Rel(original, shadow)
	if e == nil && (rel == "." || filepath.IsLocal(rel)) {
		return "", errors.New("shadow must be outside the source")
	}
	return shadow, nil
}

// Stage requires an explicit lineage, supplied by the sync marker or local
// library metadata. An existing shadow belongs to crash recovery.
func Stage(ctx context.Context, source, active, libraryID string, p Progress) (Ledger, error) {
	return Inputs{}.Stage(ctx, source, active, libraryID, p)
}

func (in Inputs) Stage(ctx context.Context, source, active, libraryID string, p Progress) (Ledger, error) {
	var ledger Ledger
	shadow, err := shadowPath(source, active)
	if err != nil {
		return ledger, err
	}
	src, err := os.OpenRoot(source)
	if err != nil {
		return ledger, err
	}
	defer src.Close()
	progress(p, "inventory", 0, 0)
	tree, closeSource, err := in.discover(ctx, src, libraryID)
	if err != nil {
		return ledger, err
	}
	defer closeSource()
	plan, err := tree.Plan()
	if err != nil {
		return ledger, err
	}
	if err = os.Mkdir(shadow, 0700); err != nil {
		return ledger, err
	}
	keep := false
	defer func() {
		if !keep {
			os.RemoveAll(shadow)
		}
	}()
	dst, err := os.OpenRoot(shadow)
	if err != nil {
		return ledger, err
	}
	defer dst.Close()
	if err = preflight(tree, dst, plan); err != nil {
		return ledger, err
	}
	if err = build(ctx, tree, dst, plan, p); err != nil {
		return ledger, err
	}
	ledger.LibraryID = libraryID
	ledger.Inputs = plan
	ledger.MappingDigest = mappingHash(tree, plan)
	ledger.Repairs = tree.Repairs
	total := len(plan)
	half := total / 2
	progress(p, "verify", 0, total)
	if ledger.Outputs, err = legacy.ScanProgress(ctx, dst, func(n int) {
		if half > 0 {
			progress(p, "verify", min(n/2, half), total)
		}
	}); err != nil {
		return ledger, err
	}
	ledger.Counts, err = audit(ctx, tree, dst, ledger, ledger.Outputs, true, func(n int) {
		if total > 0 {
			progress(p, "verify", min(half+(n+1)/2, total), total)
		}
	})
	if err != nil {
		return Ledger{}, err
	}
	if err = spaces.Write(dst, ledgerName, ledger); err != nil {
		return Ledger{}, err
	}
	if err = ctx.Err(); err != nil {
		return Ledger{}, err
	}
	keep = true
	progress(p, "verified", len(plan), len(plan))
	return ledger, nil
}

func mappingHash(t *legacy.Tree, plan []legacy.Target) string {
	routes := map[string]string{}
	for _, target := range plan {
		routes[target.Name] = target.To
	}
	data, _ := json.Marshal([]any{t.Format, t.Links, routes})
	return fmt.Sprintf("%x", sha256.Sum256(data))
}

func preflight(t *legacy.Tree, dst *os.Root, plan []legacy.Target) error {
	free, err := vault.Available(dst)
	if err != nil {
		return err
	}
	clone := vault.CanClone(t.Root, dst)
	var needed uint64 = 16 << 20
	for _, target := range plan {
		if target.Role == "duplicate" || clone && (target.Role == "material" || target.Role == "recovery") && legacy.Media(target.Name) {
			continue
		}
		needed += uint64(target.Size) + 4096
	}
	if free < needed {
		return fmt.Errorf("shadow requires at least %d free bytes, have %d", needed, free)
	}
	return nil
}

func build(ctx context.Context, t *legacy.Tree, dst *os.Root, plan []legacy.Target, p Progress) error {
	for _, s := range t.DistinctSpaces() {
		for _, child := range []string{"canvases", "materials", "conversations"} {
			dir, err := vault.Directory(dst, s.Dir()+"/"+child, true)
			if err != nil {
				return err
			}
			dir.Close()
		}
	}
	var dirs []string
	for dir := range t.Boards {
		dirs = append(dirs, dir)
	}
	slices.Sort(dirs)
	for _, dir := range dirs {
		board := t.Boards[dir]
		v, _, err := t.Original(board)
		if err != nil {
			return err
		}
		if v.Document != nil {
			if err = t.IndexBoard(board, v.Document); err != nil {
				return err
			}
		}
	}
	for i, dir := range dirs {
		if err := ctx.Err(); err != nil {
			return err
		}
		progress(p, "canvases", i, len(dirs))
		if err := t.WriteBoard(ctx, dst, t.Boards[dir]); err != nil {
			return err
		}
	}
	seen := map[string]bool{}
	for i, item := range plan {
		if err := ctx.Err(); err != nil {
			return err
		}
		progress(p, "files", i, len(plan))
		switch item.Role {
		case "history", "single", "duplicate", "metadata":
			continue
		case "chat", "session":
			if err := spaces.Write(dst, path.Dir(item.To)+"/conversation.json", item.Chat); err != nil {
				return err
			}
		}
		if seen[item.To] {
			return fmt.Errorf("conflicting destination %q", item.To)
		}
		seen[item.To] = true
		if err := writeTarget(ctx, t, dst, item); err != nil {
			return fmt.Errorf("convert %s: %w", item.Name, err)
		}
	}
	for _, s := range t.DistinctSpaces() {
		if err := spaces.Write(dst, s.Dir()+"/space.json", s); err != nil {
			return err
		}
	}
	if err := spaces.Write(dst, spaces.AliasesFile, t.Links); err != nil {
		return err
	}
	return spaces.Write(dst, spaces.Marker, t.Format)
}

func writeTarget(ctx context.Context, t *legacy.Tree, dst *os.Root, item legacy.Target) error {
	ext := strings.ToLower(path.Ext(item.Name))
	if item.Verbatim || item.Role == "recovery" || item.Role == "receipt" || item.Role == "database" || !slices.Contains([]string{".json", ".jsonl", ".md", ".txt", ".srt"}, ext) {
		return vault.Stage(ctx, t.Source(item.Name), item.Name, dst, item.To, (item.Role == "material" || item.Role == "recovery") && legacy.Media(item.Name))
	}
	data, err := t.Convert(item)
	if err != nil {
		return err
	}
	if item.Role == "schedule" {
		return t.AddSchedule(data)
	}
	if item.Role == "material" {
		for i, m := range item.Space.Materials {
			if m.ID == t.Paths[item.Name].ID {
				item.Space.Materials[i].Hash = fmt.Sprintf("%x", sha256.Sum256(data))
				item.Space.Materials[i].Size = int64(len(data))
				break
			}
		}
	}
	if !fs.ValidPath(item.To) {
		return fs.ErrInvalid
	}
	dir, err := vault.Directory(dst, path.Dir(item.To), true)
	if err != nil {
		return err
	}
	defer dir.Close()
	return vault.Publish(dir, path.Base(item.To), data)
}

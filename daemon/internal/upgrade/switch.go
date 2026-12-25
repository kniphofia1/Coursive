package upgrade

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strconv"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/upgrade/internal/legacy"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

// The generation controller owns exclusive access to these transitions.
// Persist only a digest, never a path read back as a rename destination.
type switchRecord struct {
	Digest   string `json:"ledgerSha256"`
	Previous uint64 `json:"previous,omitempty"`
}
type slot struct {
	parent                          *os.Root
	active, backup, shadow, receipt string
}

func openSlot(name string) (slot, error) {
	abs, err := filepath.Abs(name)
	if err != nil {
		return slot{}, err
	}
	base := filepath.Base(abs)
	if !filepath.IsLocal(base) || base == "." {
		return slot{}, fs.ErrInvalid
	}
	dir, err := os.OpenRoot(filepath.Dir(abs))
	if err != nil {
		return slot{}, err
	}
	return slot{dir, base, base + ".v4.bak", base + ".migrating", base + ".switch.json"}, nil
}

func (s slot) present(name string) (bool, error) {
	st, err := s.parent.Lstat(name)
	if errors.Is(err, fs.ErrNotExist) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	if !st.IsDir() {
		return false, fmt.Errorf("invalid library directory %q", name)
	}
	return true, nil
}
func (s slot) move(from, to string) error {
	if err := filecommit.MoveNew(s.parent, from, to); err != nil {
		return err
	}
	return vault.Sync(s.parent)
}
func (s slot) clear() error {
	if err := s.parent.Remove(s.receipt); err != nil {
		return err
	}
	return vault.Sync(s.parent)
}

// Activate revalidates after quiescence and after all database handles close.
// Once the old root moves, cancellation cannot interrupt the second rename.
func Activate(ctx context.Context, source, active string, p Progress) (Ledger, error) {
	return Inputs{}.activate(ctx, source, active, 0, p, nil)
}

// Replace preserves earlier backups, including any original pre-upgrade root.
func Replace(ctx context.Context, source, active string, p Progress) (Ledger, uint64, error) {
	for i := uint64(1); i > 0; i++ {
		if _, err := os.Lstat(previous(active, i)); errors.Is(err, fs.ErrNotExist) {
			l, err := Inputs{}.activate(ctx, source, active, i, p, nil)
			return l, i, err
		} else if err != nil {
			return Ledger{}, 0, err
		}
	}
	return Ledger{}, 0, fs.ErrInvalid
}
func previous(name string, i uint64) string { return name + ".previous-" + strconv.FormatUint(i, 10) }

// ActivateJoined reconciles a verified shadow with a read-only exchange.
// Both the independent conversion audit and the merged inventory are retained.
func ActivateJoined(ctx context.Context, active string, p Progress, join func(context.Context, string, Ledger) error) (Ledger, error) {
	return Inputs{}.activate(ctx, active, active, 0, p, join)
}

func (in Inputs) Activate(ctx context.Context, active string, p Progress, join func(context.Context, string, Ledger) error) (Ledger, error) {
	return in.activate(ctx, active, active, 0, p, join)
}
func (in Inputs) activate(ctx context.Context, source, active string, prior uint64, p Progress, join func(context.Context, string, Ledger) error) (Ledger, error) {
	var l Ledger
	s, err := openSlot(active)
	if prior != 0 {
		s.backup = previous(s.active, prior)
	}
	if err != nil {
		return l, err
	}
	defer s.parent.Close()
	for _, name := range []string{s.receipt, s.backup} {
		if _, err = s.parent.Lstat(name); !errors.Is(err, fs.ErrNotExist) {
			if err == nil {
				err = fmt.Errorf("existing recovery state %q", name)
			}
			return l, err
		}
	}
	for _, name := range []string{s.active, s.shadow} {
		present, err := s.present(name)
		if err != nil {
			return l, err
		}
		if !present {
			return l, fmt.Errorf("missing %q", name)
		}
	}
	l, err = in.verify(ctx, source, filepath.Join(s.parent.Name(), s.shadow), p)
	if err != nil {
		return l, err
	}
	if join != nil {
		if err = s.join(ctx, source, &l, join, in); err != nil {
			return l, err
		}
	}
	hash, _, err := vault.Digest(ctx, s.parent, s.shadow+"/"+ledgerName)
	if err != nil {
		return l, err
	}
	if err = ctx.Err(); err != nil {
		return l, err
	}
	if err = spaces.Write(s.parent, s.receipt, switchRecord{Digest: hash, Previous: prior}); err != nil {
		return l, err
	}
	progress(p, "prepared", 0, 2)
	if err = s.move(s.active, s.backup); err != nil {
		return l, errors.Join(err, s.recover())
	}
	progress(p, "retained", 1, 2)
	if err = s.move(s.shadow, s.active); err != nil {
		return l, errors.Join(err, s.recover())
	}
	progress(p, "published", 2, 2)
	return l, s.clear()
}

// Recover runs before opening SQLite. Before publication a missing active
// root is rolled back. After publication only an intact candidate is accepted.
// Unknown leftovers are never treated as disposable.
func Recover(active string) error {
	s, err := openSlot(active)
	if err != nil {
		return err
	}
	defer s.parent.Close()
	return s.recover()
}
func (s slot) recover() error {
	var record switchRecord
	if err := spaces.Read(s.parent, s.receipt, &record); err != nil {
		if errors.Is(err, fs.ErrNotExist) {
			return nil
		}
		return err
	}
	if record.Previous != 0 {
		s.backup = previous(s.active, record.Previous)
	}
	if len(record.Digest) != 64 {
		return spaces.ErrGraph
	}
	active, err := s.present(s.active)
	if err != nil {
		return err
	}
	backup, err := s.present(s.backup)
	if err != nil {
		return err
	}
	shadow, err := s.present(s.shadow)
	if err != nil {
		return err
	}
	switch {
	case active && !backup && shadow:
		return s.clear()
	case !active && backup:
		if err = s.move(s.backup, s.active); err != nil {
			return err
		}
		return s.clear()
	case active && backup && !shadow:
		if err = s.verifyPublished(record); err != nil {
			if e := s.move(s.active, s.shadow); e != nil {
				return errors.Join(e, err)
			}
			if e := s.move(s.backup, s.active); e != nil {
				return errors.Join(e, err)
			}
			return errors.Join(err, s.clear())
		}
		return s.clear()
	default:
		return fmt.Errorf("ambiguous library switch state")
	}
}

func (s slot) verifyPublished(record switchRecord) error {
	root, err := vault.Directory(s.parent, s.active, false)
	if err != nil {
		return err
	}
	defer root.Close()
	ctx := context.Background()
	hash, _, err := vault.Digest(ctx, root, ledgerName)
	if err != nil {
		return err
	}
	if hash != record.Digest {
		return errors.New("unverified switch ledger")
	}
	var l Ledger
	if err = spaces.Read(root, ledgerName, &l); err != nil {
		return err
	}
	files, err := legacy.Scan(ctx, root)
	if err != nil {
		return err
	}
	files = slices.DeleteFunc(files, func(f legacy.File) bool { return f.Name == ledgerName })
	expected := l.Outputs
	if l.Joined != nil {
		expected = l.Joined
	}
	if !slices.Equal(files, expected) {
		return errors.New("changed shadow after switch")
	}
	return nil
}

// Restore moves a failed candidate aside without destroying either library.
// A receipt also covers a crash between these two renames.
func Restore(active string, prior uint64) error {
	s, e := openSlot(active)
	if e != nil {
		return e
	}
	defer s.parent.Close()
	if prior != 0 {
		s.backup = previous(s.active, prior)
	}
	ok, e := s.present(s.backup)
	if e != nil || !ok {
		return errors.Join(e, fs.ErrNotExist)
	}
	hash, _, e := vault.Digest(context.Background(), s.parent, s.active+"/"+ledgerName)
	if e != nil {
		return e
	}
	if e = spaces.Write(s.parent, s.receipt, switchRecord{Digest: hash, Previous: prior}); e != nil {
		return e
	}
	if e = s.move(s.active, s.shadow); e != nil {
		return e
	}
	return s.recover()
}

// RetainShadow gives abandoned staging directories stable names for inspection.
func RetainShadow(active string) error {
	s, e := openSlot(active)
	if e != nil {
		return e
	}
	defer s.parent.Close()
	ok, e := s.present(s.shadow)
	if e != nil || !ok {
		return e
	}
	for i := 1; ; i++ {
		name := s.shadow + ".retained-" + strconv.Itoa(i)
		if _, err := s.parent.Lstat(name); errors.Is(err, fs.ErrNotExist) {
			return s.move(s.shadow, name)
		} else if err != nil {
			return err
		}
	}
}

func (s slot) join(ctx context.Context, source string, l *Ledger, merge func(context.Context, string, Ledger) error, in Inputs) error {
	shadow := filepath.Join(s.parent.Name(), s.shadow)
	if err := merge(ctx, shadow, *l); err != nil {
		return err
	}
	dst, err := s.parent.OpenRoot(s.shadow)
	if err != nil {
		return err
	}
	defer dst.Close()
	graph, err := spaces.Open(dst)
	if err != nil {
		return err
	}
	if graph.Format.LibraryID != l.LibraryID {
		return spaces.ErrGraph
	}
	files, err := legacy.Scan(ctx, dst)
	if err != nil {
		return err
	}
	l.Joined = slices.DeleteFunc(files, func(f legacy.File) bool { return f.Name == ledgerName })
	if err = spaces.Write(dst, ledgerName, l); err != nil {
		return err
	}
	src, err := os.OpenRoot(source)
	if err != nil {
		return err
	}
	defer src.Close()
	tree, closeSource, err := in.discover(ctx, src, l.LibraryID)
	if err != nil {
		return err
	}
	defer closeSource()
	now := tree.Files
	if len(now) != len(l.Inputs) {
		return spaces.ErrGraph
	}
	for i, v := range now {
		if v != l.Inputs[i].File {
			return errors.New("source changed while joining")
		}
	}
	return nil
}

// ReadLedger provides migration metadata without exporting a legacy parser.
func ReadLedger(active string) (Ledger, error) {
	var l Ledger
	root, err := os.OpenRoot(active)
	if err != nil {
		return l, err
	}
	defer root.Close()
	err = spaces.Read(root, ledgerName, &l)
	return l, err
}

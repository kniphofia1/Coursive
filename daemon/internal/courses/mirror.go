package courses

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log"
	"os"
	"path"
	"runtime"
	"slices"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/canvasfiles"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

// A prepared journal has rollback images. Once the verified postimages
// are committed on disk, losing the SQLite index cannot undo the write.
// The SQL token resolves ambiguous outcomes before the disk transition.
const JournalDir = ".mirror-journal"

const JournalPublicationLease = ".publish.lock"

type JournalEntry = vault.Entry

type Journal = vault.Journal

// mirrorTx journals the file changes of one index transaction.
type MirrorTx struct {
	catalogCommit func(bool)
	l             *Service
	J             Journal
}

func (l *Service) BeginMirror() *MirrorTx {
	return &MirrorTx{l: l, J: Journal{Token: canvas.NewID(), Phase: vault.Prepared}}
}

func (m *MirrorTx) Token() string { return m.J.Token }

func (l *Service) OpenMirrorJournal(create bool) (*os.Root, error) {
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	return openMirrorJournalDirectory(root, create)
}

// A missing directory is an empty journal when create is false.
func openMirrorJournalDirectory(root *os.Root, create bool) (*os.Root, error) {
	dir, err := canvas.OpenRootedDirectory(root, JournalDir)
	if errors.Is(err, os.ErrNotExist) {
		if !create {
			return nil, nil
		}
		if err := vault.At(root).Mkdir(JournalDir, 0o700); err != nil && !errors.Is(err, os.ErrExist) {
			return nil, err
		}
		dir, err = canvas.OpenRootedDirectory(root, JournalDir)
		if errors.Is(err, os.ErrNotExist) {
			return nil, canvas.FileChanged(JournalDir)
		}
	}
	if errors.Is(err, canvas.ErrStudyInvalid) {
		return nil, fmt.Errorf("%w: invalid mirror journal directory", canvas.ErrStudyInvalid)
	}
	return dir, err
}

func checkJournalLeaf(dir *os.Root, name string) error {
	info, err := dir.Lstat(name)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err == nil && !info.Mode().IsRegular() {
		return fmt.Errorf("%w: expected a regular file at %q", canvas.ErrStudyInvalid, name)
	}
	return err
}

// publishJSON uses the same guarded publication as other journal files.
func (m *MirrorTx) PublishJSON(rel string, value any) error {
	return m.writeJSON(rel, value, false)
}

func (m *MirrorTx) writeJSON(rel string, value any, vacant bool) error {
	root, err := os.OpenRoot(m.l.Root)
	if err != nil {
		return err
	}
	defer root.Close()
	if dir := path.Dir(rel); dir != "." {
		if err := canvas.CheckedLibraryDir(root, dir, value != nil); err != nil &&
			!(value == nil && errors.Is(err, os.ErrNotExist)) {
			return err
		}
	}
	var before []byte
	if !vacant {
		before, err = MirrorFileBytes(root, rel)
		if err != nil {
			return err
		}
	}
	if value == nil {
		return m.ReplaceRooted(root, rel, before, nil)
	}
	raw, err := json.MarshalIndent(value, "", "  ")
	if err != nil {
		return err
	}
	return m.ReplaceRooted(root, rel, before, append(raw, '\n'))
}

func (m *MirrorTx) Record(e JournalEntry) error {
	m.J.Entries = append(m.J.Entries, e)
	if err := m.Save(); err != nil {
		m.J.Entries = m.J.Entries[:len(m.J.Entries)-1]
		return err
	}
	return nil
}

func (m *MirrorTx) Move(root *os.Root, from, to string) error {
	return m.MoveWithRollbackHash(root, from, to, nil)
}

// A rollback hash keeps recovery from taking an independently changed file.
func (m *MirrorTx) MoveWithRollbackHash(root *os.Root, from, to string, hash *string) error {
	info, err := root.Lstat(from)
	if err != nil {
		return err
	}
	if !info.Mode().IsRegular() && !info.IsDir() {
		return canvas.ErrStudyInvalid
	}
	if err := vacantCoursePath(root, to); err != nil {
		return err
	}
	if err := m.Record(JournalEntry{Path: from, MoveTo: to, AfterHash: hash}); err != nil {
		return err
	}
	if info.Mode().IsRegular() || path.Dir(to) == m.J.CoursewareStage || from == m.J.CoursewareStage+"/output" {
		return canvas.MoveVacantCourseFile(root, from, to)
	}
	return vault.At(root).Rename(from, to)
}

func (m *MirrorTx) ReplaceRooted(root *os.Root, rel string, before, after []byte) error {
	current, err := MirrorFileBytes(root, rel)
	if err != nil {
		return err
	}
	if (current == nil) != (before == nil) || !bytes.Equal(current, before) {
		return fmt.Errorf("%w: file changed at %q", canvas.ErrStudyConflict, rel)
	}
	hash := ""
	if after != nil {
		hash = vault.MaterialHash(after)
	}
	if err := m.Record(JournalEntry{Path: rel, Existed: before != nil, Old: before, Rooted: true, AfterHash: &hash}); err != nil {
		return err
	}
	if after == nil {
		if before == nil {
			return nil // the delete was already reflected on disk
		}
		if err := vault.At(root).Remove(rel); err != nil {
			return err
		}
		dir, err := vault.Directory(root, path.Dir(rel), false)
		if err != nil {
			return err
		}
		defer dir.Close()
		return vault.Sync(dir)
	}
	return vault.Publish(root, rel, after)
}

// A missing file has a nil image. An existing empty file has a non-nil image.
func MirrorFileBytes(root *os.Root, rel string) ([]byte, error) {
	f, err := canvas.OpenRootedRegularFile(root, rel)
	switch {
	case errors.Is(err, os.ErrNotExist):
		return nil, nil
	case errors.Is(err, canvas.ErrStudyInvalid):
		return nil, fmt.Errorf("%w: expected a regular file at %q", canvas.ErrStudyConflict, rel)
	case err != nil:
		return nil, err
	}
	defer f.Close()
	return io.ReadAll(f)
}

func (m *MirrorTx) Save() error {
	dir, err := m.l.OpenMirrorJournal(true)
	if err != nil {
		return err
	}
	defer dir.Close()
	return WriteMirrorJournal(dir, m.J.Token+".json", m.J)
}

func WriteMirrorJournal(dir *os.Root, name string, j Journal) error {
	lease, err := AcquireLibraryLease(dir, JournalPublicationLease)
	if err != nil {
		return err
	}
	if lease == nil {
		return canvas.FileChanged(JournalDir)
	}
	defer lease.Close()
	if err := checkJournalLeaf(dir, name); err != nil {
		return err
	}
	b, err := json.Marshal(j)
	if err != nil {
		return err
	}
	return vault.Publish(dir, name, b)
}

// finish settles the files once the index transaction returned err.
func (m *MirrorTx) Finish(ctx context.Context, err error) {
	// SQLite may report cancellation after files were published.
	ctx = context.WithoutCancel(ctx)
	committed := err == nil
	if m.catalogCommit != nil {
		defer func() { m.catalogCommit(committed) }()
	}
	if len(m.J.Entries) == 0 && m.J.CoursewareStage == "" {
		return
	}
	if !committed {
		ok, qerr := m.l.Store.MirrorCommitted(ctx, m.J.Token)
		if qerr != nil {
			log.Printf("mirror %s: outcome unknown, left for recovery: %v", m.J.Token, qerr)
			return
		}
		committed = ok
	}
	if err := m.l.SettleMirror(ctx, m.J, committed); err != nil {
		log.Printf("mirror %s: %v", m.Token(), err)
	}
}

// settleMirror is shared by normal completion and startup recovery. A token
// recorded in SQLite proves that the published files belong to a commit.
func (l *Service) SettleMirror(ctx context.Context, j Journal, committed bool) error {
	dir, err := l.OpenMirrorJournal(false)
	if err != nil {
		return err
	}
	if dir != nil {
		defer dir.Close()
	}
	return l.settleMirrorInDir(ctx, dir, j, committed)
}

func (l *Service) settleMirrorInDir(ctx context.Context, dir *os.Root, j Journal, committed bool) error {
	if j.CoursewareStage != "" {
		if _, err := coursewareStageFor(j); err != nil {
			return err
		}
	}
	persist := func(updated Journal) error {
		if dir == nil {
			return os.ErrNotExist
		}
		return WriteMirrorJournal(dir, updated.Token+".json", updated)
	}
	if committed && j.Phase == vault.Prepared && len(j.Entries) > 0 {
		root, e := os.OpenRoot(l.Root)
		if e != nil {
			return e
		}
		defer root.Close()
		if e = j.Advance(root, vault.FilesCommitted, persist); e != nil {
			return e
		}
	}
	if committed && j.Phase == vault.FilesCommitted {
		if err := j.Advance(nil, vault.Indexed, persist); err != nil {
			return err
		}
	}
	if !committed {
		pending, err := l.restoreJournalEntries(ctx, j, false)
		if err != nil {
			return err
		}
		if len(pending) > 0 {
			if dir == nil {
				return os.ErrNotExist
			}
			j.Entries = pending
			from := j.Token + ".json"
			if err := WriteMirrorJournal(dir, from, j); err != nil {
				return err
			}
			if err := filecommit.MoveNew(dir, from, mirrorConflictName(j)); err != nil {
				return err
			}
			log.Printf("mirror journal %s: retained conflicting files", j.Token)
			return syncDirectory(dir.Open("."))
		}
	}
	if j.CoursewareStage != "" {
		if err := l.DiscardCoursewareStage(j.CoursewareStage); err != nil {
			return err
		}
	}
	if committed && j.Phase == vault.Indexed {
		if err := j.Advance(nil, vault.Cleaned, persist); err != nil {
			return err
		}
	}
	return l.dropJournalInDir(ctx, dir, j.Token)
}

func mirrorConflictName(j Journal) string {
	if courseBatchID.MatchString(j.BatchID) {
		return j.BatchID + "." + j.Token + ".conflict"
	}
	return j.Token + ".conflict"
}

func (l *Service) restoreJournalEntries(ctx context.Context, j Journal, repair bool) ([]JournalEntry, error) {
	var pending []JournalEntry
	var failure error
	for i := len(j.Entries) - 1; i >= 0; i-- {
		entry := j.Entries[i]
		if err := l.RestoreEntry(ctx, entry, j.CoursewareStage, repair); err != nil {
			if errors.Is(err, canvas.ErrStudyConflict) {
				pending = append(pending, entry)
			} else {
				failure = errors.Join(failure, fmt.Errorf("restore %s: %w", entry.Path, err))
			}
		}
	}
	slices.Reverse(pending)
	return pending, failure
}

func (l *Service) RestoreEntry(ctx context.Context, e JournalEntry, stage string, repair bool) error {
	if !JournalPathValid(e.Path) || (e.MoveTo != "" && !JournalPathValid(e.MoveTo)) {
		return canvas.ErrStudyInvalid
	}
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return err
	}
	defer root.Close()
	if e.MoveTo != "" {
		return restoreMirrorMove(ctx, root, e, stage, repair)
	}
	if dir := path.Dir(e.Path); dir != "." {
		if err := canvas.CheckedLibraryDir(root, dir, false); err != nil {
			if !e.Existed && errors.Is(err, os.ErrNotExist) {
				return nil
			}
			return err
		}
	}
	if e.AfterHash != nil {
		current, err := MirrorFileBytes(root, e.Path)
		if err != nil {
			return err
		}
		if (current != nil) == e.Existed && bytes.Equal(current, e.Old) {
			return nil // change never published, or already restored
		}
		if repair {
			// A retained conflict may have been edited since rollback stopped.
			// Manual repair only publishes to a vacant path.
			if current != nil || !e.Existed {
				return canvas.FileChanged(e.Path)
			}
			err := filecommit.Create(root, e.Path, bytes.NewReader(e.Old), 0600)
			if errors.Is(err, os.ErrExist) {
				return canvas.FileChanged(e.Path)
			}
			return err
		}
		hash := ""
		if current != nil {
			hash = vault.MaterialHash(current)
		}
		if hash != *e.AfterHash {
			return fmt.Errorf("%w: independently changed file %q", canvas.ErrStudyConflict, e.Path)
		}
	} else if err := checkJournalLeaf(root, e.Path); err != nil {
		return err
	}
	if e.Existed {
		if !e.Rooted {
			return filecommit.Replace(root, e.Path, bytes.NewReader(e.Old), 0644)
		}
		return filecommit.PrivateBytes(root, e.Path, e.Old)
	}
	if err := vault.At(root).Remove(e.Path); !errors.Is(err, os.ErrNotExist) {
		return err
	}
	return nil
}

func JournalPathValid(rel string) bool {
	return fs.ValidPath(rel) && canvasfiles.PortablePath(rel)
}

func restoreMirrorMove(ctx context.Context, root *os.Root, e JournalEntry, stage string, repair bool) error {
	disposable := stage != "" && (e.Path == stage+"/output" || strings.HasPrefix(e.Path, stage+"/output/"))
	stagedRemoval := stage != "" && path.Dir(e.MoveTo) == stage
	if err := canvas.CheckedLibraryDir(root, path.Dir(e.Path), false); err != nil &&
		!(disposable && errors.Is(err, os.ErrNotExist)) {
		return err
	}
	if err := canvas.CheckedLibraryDir(root, path.Dir(e.MoveTo), false); err != nil &&
		!((disposable || stagedRemoval) && errors.Is(err, os.ErrNotExist)) {
		return err
	}
	beforeInfo, before := root.Lstat(e.Path)
	afterInfo, after := root.Lstat(e.MoveTo)
	if disposable && os.IsNotExist(before) && os.IsNotExist(after) {
		return nil // Stage cleanup finished before the journal could be removed.
	}
	if before == nil && os.IsNotExist(after) {
		return nil
	}
	if after == nil && (os.IsNotExist(before) || (before == nil && os.SameFile(beforeInfo, afterInfo))) {
		if !afterInfo.Mode().IsRegular() && !afterInfo.IsDir() {
			return canvas.FileChanged(e.MoveTo)
		}
		if e.AfterHash != nil {
			if !afterInfo.Mode().IsRegular() {
				return canvas.FileChanged(e.MoveTo)
			}
			hash, _, err := canvas.CourseFileVersion(ctx, root, e.MoveTo)
			if err != nil {
				return err
			}
			if hash != *e.AfterHash {
				return canvas.FileChanged(e.MoveTo)
			}
		}
		if before == nil {
			return vault.At(root).Remove(e.MoveTo)
		}
		if repair || afterInfo.Mode().IsRegular() || stagedRemoval || disposable {
			return canvas.MoveVacantCourseFile(root, e.MoveTo, e.Path)
		}
		return vault.At(root).Rename(e.MoveTo, e.Path)
	}
	if before != nil && !os.IsNotExist(before) {
		return before
	}
	if after != nil && !os.IsNotExist(after) {
		return after
	}
	return fmt.Errorf("%w: ambiguous move %q to %q", canvas.ErrStudyConflict, e.Path, e.MoveTo)
}

func (l *Service) dropJournal(ctx context.Context, token string) error {
	dir, err := l.OpenMirrorJournal(false)
	if err != nil {
		return err
	}
	if dir != nil {
		defer dir.Close()
	}
	return l.dropJournalInDir(ctx, dir, token)
}

func (l *Service) dropJournalInDir(ctx context.Context, dir *os.Root, token string) error {
	if dir != nil {
		name := token + ".json"
		if err := checkJournalLeaf(dir, name); err != nil {
			return err
		}
		if err := vault.At(dir).Remove(name); err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
		if err := syncDirectory(dir.Open(".")); err != nil {
			return err
		}
	}
	return l.Store.ForgetMirrorCommit(ctx, token)
}

// Called after startup recovery, under the same lock as journal publication.
func (l *Service) pruneOrphanMirrorCommits(ctx context.Context) error {
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return err
	}
	defer root.Close()
	for _, kind := range coursewareStageKinds {
		lease, err := acquireArtifactLease(root, kind, "")
		if err != nil || lease == nil {
			return err
		}
		defer lease.Close()
	}
	dir, err := openMirrorJournalDirectory(root, false)
	if err != nil {
		return err
	}
	if dir == nil {
		return l.Store.PruneOrphanMirrorCommits(ctx)
	}
	defer dir.Close()
	entries, err := fs.ReadDir(dir.FS(), ".")
	if err != nil {
		return err
	}
	for _, d := range entries {
		if strings.HasSuffix(d.Name(), ".json") || strings.HasSuffix(d.Name(), ".conflict") {
			return nil
		}
	}
	return l.Store.PruneOrphanMirrorCommits(ctx)
}

// recoverMirrors settles journals left by an interrupted write. The caller
// holds l.commits.
func (l *Service) RecoverMirrors(ctx context.Context) error {
	dir, err := l.OpenMirrorJournal(false)
	if err != nil || dir == nil {
		return err
	}
	defer dir.Close()
	ents, err := fs.ReadDir(dir.FS(), ".")
	if err != nil {
		return err
	}
	if err := pruneJournalPublications(dir, ents); err != nil {
		log.Printf("prune mirror journal publications: %v", err)
	}
	for _, d := range ents {
		token, ok := strings.CutSuffix(d.Name(), ".json")
		if !ok {
			continue
		}
		j, err := readMirrorJournal(dir, token)
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			return err
		}
		if j.CoursewareStage != "" {
			err = l.recoverCoursewareMirror(ctx, dir, j)
		} else {
			err = l.recoverMirror(ctx, dir, j)
		}
		if err != nil {
			return fmt.Errorf("mirror journal %s: %w", d.Name(), err)
		}
	}
	return nil
}

func pruneJournalPublications(dir *os.Root, entries []fs.DirEntry) error {
	var abandoned []string
	for _, d := range entries {
		if d.Type().IsRegular() && filecommit.IsPublicationTemp(d.Name()) {
			abandoned = append(abandoned, d.Name())
		}
	}
	if len(abandoned) == 0 {
		return nil
	}
	// commits coordinates this Library instance. The lease also excludes
	// an active journal publication by a second process.
	lease, err := AcquireLibraryLease(dir, JournalPublicationLease)
	if err != nil || lease == nil {
		return err
	}
	defer lease.Close()
	for _, name := range abandoned {
		info, err := dir.Lstat(name)
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			return err
		}
		if info.Mode().IsRegular() {
			if err := vault.At(dir).Remove(name); err != nil && !errors.Is(err, os.ErrNotExist) {
				return err
			}
		}
	}
	return syncDirectory(dir.Open("."))
}

func readMirrorJournal(dir *os.Root, token string) (Journal, error) {
	j, err := readMirrorJournalFile(dir, token+".json")
	if err == nil && j.Token != token {
		err = fmt.Errorf("mirror journal %s: incorrect token", token)
	}
	return j, err
}

func readMirrorJournalFile(dir *os.Root, name string) (Journal, error) {
	var j Journal
	file, err := canvas.OpenRootedRegularFile(dir, name)
	if err != nil {
		return j, err
	}
	defer file.Close()
	b, err := io.ReadAll(file)
	if err != nil {
		return j, err
	}
	wire := struct {
		*Journal
		ParseStage string `json:"parse_stage"`
	}{Journal: &j}
	if err := json.Unmarshal(b, &wire); err != nil || !coursewareStageID.MatchString(j.Token) {
		return j, fmt.Errorf("mirror journal %s: unreadable", name)
	}
	if j.CoursewareStage == "" {
		j.CoursewareStage = wire.ParseStage
	} else if wire.ParseStage != "" && wire.ParseStage != j.CoursewareStage {
		return j, fmt.Errorf("mirror journal %s: conflicting stage", name)
	}
	return j, nil
}

func (l *Service) recoverMirror(ctx context.Context, dir *os.Root, j Journal) error {
	// An interrupted exclusive move can leave both journal names linked.
	if retained, err := dir.Lstat(mirrorConflictName(j)); err == nil && retained.Mode().IsRegular() {
		if active, err := dir.Lstat(j.Token + ".json"); err == nil && os.SameFile(active, retained) {
			return l.dropJournalInDir(ctx, dir, j.Token)
		}
	}
	switch j.Phase {
	case vault.FilesCommitted, vault.Indexed, vault.Cleaned:
		if j.Phase == vault.FilesCommitted {
			root, e := os.OpenRoot(l.Root)
			if e != nil {
				return e
			}
			defer root.Close()
			if e = j.Verify(root); e != nil {
				return e
			}
		}
		return l.settleMirrorInDir(ctx, dir, j, true)
	case "", vault.Prepared:
	default:
		return fmt.Errorf("unknown journal phase %q", j.Phase)
	}
	ok, err := l.Store.MirrorCommitted(ctx, j.Token)
	if err != nil {
		return err
	}
	return l.settleMirrorInDir(ctx, dir, j, ok)
}

func syncDir(dir string) error { return syncDirectory(os.Open(dir)) }

func syncDirectory(f *os.File, err error) error {
	if err != nil {
		return err
	}
	defer f.Close()
	if runtime.GOOS == "windows" {
		// FlushFileBuffers rejects directory handles. The journal and
		// mirrored files themselves are flushed before replacement.
		return nil
	}
	return f.Sync()
}

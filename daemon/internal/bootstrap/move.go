package bootstrap

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/json"
	"errors"
	"io/fs"
	"log/slog"
	"os"
	"path/filepath"

	"github.com/walkerkiller/coursive/daemon/internal/locations"
	"github.com/walkerkiller/coursive/daemon/internal/upgrade"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

const libraryFolderName = "Coursive"

// spaceReserve stays free on the target for the index and new work.
const spaceReserve = 256 << 20

// pendingMove is the journal of a move whose switch is not written yet.
type pendingMove struct {
	From string `json:"from"`
	To   string `json:"to"`
	// Copy names the unfinished copy in To. It is empty for a rename.
	Copy string `json:"copy,omitempty"`
}

type movePlan struct {
	Folder     string `json:"folder"`
	SameVolume bool   `json:"same_volume"`
	Needed     uint64 `json:"needed"`
	Free       uint64 `json:"free"`
}

type libraryPlace struct {
	Folder   string `json:"folder"`
	Fixed    bool   `json:"fixed"`
	Missing  bool   `json:"missing"`
	Previous string `json:"previous"`
}

func isFolder(name string) bool {
	_, err := vault.StatDirectory(name)
	return err == nil
}

// recoverMove finishes or undoes a move that a crash interrupted before the
// switch was written. A renamed folder exists under one name only. A copy never
// went live, so the original stays the library.
func recoverMove(fields configFields, selected string) (string, error) {
	raw, ok := fields[fieldMove]
	if !ok {
		return selected, nil
	}
	var move pendingMove
	if json.Unmarshal(raw, &move) != nil || !filepath.IsAbs(move.From) || !filepath.IsAbs(move.To) {
		return "", vault.ErrInvalidRecord
	}
	switch {
	case isFolder(move.From):
		if move.Copy != "" {
			if err := discardCopy(move.To, move.Copy); err != nil {
				slog.Warn("remove an unfinished library copy", "err", err)
			}
		}
	case move.Copy == "" && isFolder(move.To):
		selected = move.To
		fields.set(fieldMoved, move.From)
	default:
		// The drive is away. Decide when it is back.
		return selected, nil
	}
	delete(fields, fieldMove)
	return selected, nil
}

func (h *DaemonHost) location() string {
	h.mu.Lock()
	defer h.mu.Unlock()
	return h.root
}

func (h *DaemonHost) setLocation(root string) {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.root = root
}

// A library named by the launcher belongs to that launcher.
func (h *DaemonHost) fixedLibrary() bool { return h.opts.Library != "" || h.opts.DefaultLibrary == "" }

// missingLibrary reports a chosen folder that is not there. Creating it would
// hide the learner's library behind an empty one.
func (h *DaemonHost) missingLibrary() bool {
	if h.fixedLibrary() || filepath.Clean(h.root) == filepath.Clean(h.opts.DefaultLibrary) || isFolder(h.root) {
		return false
	}
	joining, err := present(h.prior())
	return err != nil || !joining
}

func (h *DaemonHost) place(ctx context.Context) (libraryPlace, error) {
	s := h.status()
	out := libraryPlace{Folder: h.location(), Fixed: h.fixedLibrary(), Missing: s.Stage == stageMissing}
	fields, err := readConfig(ctx, h.opts.DataDir)
	if err == nil {
		out.Previous, err = fields.text(fieldPrevious)
	}
	return out, err
}

func (h *DaemonHost) forgetPrevious(ctx context.Context) error {
	return editConfig(ctx, h.opts.DataDir, func(fields configFields) error {
		delete(fields, fieldPrevious)
		return nil
	})
}

// planMove changes nothing that remains. It tests the target the way the
// library will use it.
func (h *DaemonHost) planMove(ctx context.Context, chosen string) (movePlan, error) {
	var plan movePlan
	if h.fixedLibrary() {
		return plan, errors.New("此设备的资料库位置不能更改")
	}
	if h.status().State != "active" {
		return plan, errors.New("已有操作正在进行")
	}
	from, err := filepath.EvalSymlinks(h.location())
	if err != nil {
		return plan, err
	}
	if upgrade.HasBackup(h.location()) {
		return plan, errors.New("请先在数据与同步中清理旧版资料库备份")
	}
	if pending, err := present(h.joinJournal()); err != nil || pending {
		return plan, errors.New("资料库正在加入同步，请稍后再试")
	}
	// Private data inside the library would move away under the running daemon.
	if err = locations.Separate(from, h.opts.DataDir); err != nil {
		return plan, err
	}
	if plan.Folder, err = locations.Within(chosen, libraryFolderName); err != nil {
		return plan, err
	}
	if plan.Folder == from {
		return plan, errors.New("资料库已经在这个文件夹里")
	}
	others := []string{from, h.opts.DataDir}
	if g, done := h.slot.Acquire(); g != nil {
		others = append(others, g.server.Data.Status().LocalFolder, g.server.Lib.Courses.RecordingFolder())
		done()
	}
	if err = locations.Separate(plan.Folder, others...); err != nil {
		return plan, err
	}
	parent, name, err := vault.ExternalParent(plan.Folder)
	if err != nil {
		return plan, locations.ErrNotFolder
	}
	defer parent.Close()
	if dir, err := vault.Directory(parent, name, false); err == nil {
		entries, err := fs.ReadDir(dir.FS(), ".")
		dir.Close()
		if err != nil || len(entries) > 0 {
			return plan, errors.New("所选位置已有名为 Coursive 的非空文件夹，请另选一个")
		}
	} else if !errors.Is(err, os.ErrNotExist) {
		return plan, locations.ErrNotFolder
	}
	if err = probeLibraryVolume(ctx, parent); err != nil {
		slog.Warn("library folder check", "err", err)
		return plan, errors.New("这个磁盘不能可靠保存资料库，请另选一个")
	}
	plan.SameVolume = sameVolume(from, parent)
	if plan.Free, err = vault.Available(parent); err != nil {
		return plan, err
	}
	if plan.Needed, err = librarySize(ctx, from); err != nil {
		return plan, err
	}
	if !plan.SameVolume && plan.Free < plan.Needed+spaceReserve {
		return plan, errors.New("所选磁盘的可用空间不足")
	}
	return plan, nil
}

// probeLibraryVolume needs exclusive renames and a write-ahead database with
// two connections. Many network and card file systems lack one of them.
func probeLibraryVolume(ctx context.Context, parent *os.Root) error {
	name := ".coursive-check-" + rand.Text()
	if err := parent.Mkdir(name, 0o700); err != nil {
		return err
	}
	defer parent.RemoveAll(name)
	dir, err := parent.OpenRoot(name)
	if err != nil {
		return err
	}
	defer dir.Close()
	if err = vault.Publish(dir, "first", []byte("coursive")); err != nil {
		return err
	}
	if err = filecommit.MoveNew(dir, "first", "second"); err != nil {
		return err
	}
	file := filepath.Join(parent.Name(), name, "check.db")
	var connections [2]*sql.DB
	for i := range connections {
		db, err := sql.Open("sqlite", file)
		if err != nil {
			return err
		}
		defer db.Close()
		connections[i] = db
	}
	var mode string
	if err = connections[0].QueryRowContext(ctx, "PRAGMA journal_mode=WAL").Scan(&mode); err != nil {
		return err
	}
	if mode != "wal" {
		return errors.New("no write-ahead log")
	}
	if _, err = connections[0].ExecContext(ctx, "CREATE TABLE t(v); INSERT INTO t VALUES(1)"); err != nil {
		return err
	}
	var n int
	if err = connections[1].QueryRowContext(ctx, "SELECT COUNT(*) FROM t").Scan(&n); err == nil && n != 1 {
		err = errors.New("a second connection cannot read the database")
	}
	return err
}

// sameVolume moves an empty folder between the two parents, exactly as the
// library would move.
func sameVolume(from string, target *os.Root) bool {
	source, _, err := vault.ExternalParent(from)
	if err != nil {
		return false
	}
	defer source.Close()
	name := ".coursive-check-" + rand.Text()
	if source.Mkdir(name, 0o700) != nil {
		return false
	}
	defer source.Remove(name)
	if filecommit.MoveNewBetween(source, name, target, name+"-moved") != nil {
		return false
	}
	return target.Remove(name+"-moved") == nil
}

func (h *DaemonHost) beginMove(ctx context.Context, chosen string) (Status, error) {
	plan, err := h.planMove(ctx, chosen)
	if err != nil {
		return h.status(), err
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.ctx.Err() != nil || h.state.State != "active" {
		return h.state, errors.New("已有操作正在进行")
	}
	h.state.State, h.state.Kind, h.state.Stage = "upgrading", kindMove, "copying"
	h.state.Error, h.state.Operation = "", rand.Text()
	h.state.Done, h.state.Total = 0, 0
	h.bus.Publish("upgrade", h.state)
	h.wait.Go(func() { h.move(plan) })
	return h.state, nil
}

// move owns the library until it returns. Until the switch is written every
// failure leaves the old folder in use.
func (h *DaemonHost) move(plan movePlan) {
	original := h.location()
	from, err := filepath.EvalSymlinks(original)
	if err != nil {
		h.failed(err, true)
		return
	}
	var copied *libraryCopy
	if !plan.SameVolume {
		if copied, err = h.startCopy(from, plan.Folder); err == nil {
			defer copied.close()
			err = copied.pass(h.ctx, false, h.copyProgress())
		}
		if err != nil {
			h.failed(errors.Join(err, h.cancelMove(plan.Folder, copied)), true)
			return
		}
	}
	if !h.quiesce() {
		if err := h.cancelMove(plan.Folder, copied); err != nil {
			slog.Warn("cancel a library move", "err", err)
		}
		return
	}
	// The library is closed from here on.
	epoch := h.status().Epoch + 1
	if copied == nil {
		if err = h.renameLibrary(from, plan.Folder); err != nil && isFolder(from) {
			slog.Warn("library rename, copying instead", "err", err)
			if copied, err = h.startCopy(from, plan.Folder); err == nil {
				defer copied.close()
			}
		}
	}
	if err == nil && copied != nil {
		if err = copied.pass(h.ctx, true, h.copyProgress()); err == nil {
			h.progress("verifying", 0, 1)
			err = copied.verify(h.ctx)
		}
	}
	if err == nil {
		h.progress("opening", 0, 1)
		if err = h.switchLibrary(original, plan.Folder, copied != nil); err == nil {
			if err = h.activate(epoch, false, ""); err == nil {
				if copied != nil {
					copied.settle()
				}
				return
			}
			if e := h.switchBack(original, from, plan.Folder, copied != nil); e != nil {
				// The settings still name the new folder, which is complete.
				h.failed(errors.Join(err, e), false)
				return
			}
		}
	}
	err = errors.Join(err, h.cancelMove(plan.Folder, copied))
	if h.ctx.Err() == nil && isFolder(h.location()) {
		if e := h.activate(epoch, false, err.Error()); e == nil {
			return
		} else {
			err = errors.Join(err, e)
		}
	}
	h.failed(err, false)
}

func (h *DaemonHost) journal(move pendingMove) error {
	raw, err := json.Marshal(move)
	if err != nil {
		return err
	}
	return editConfig(h.ctx, h.opts.DataDir, func(fields configFields) error {
		fields[fieldMove] = raw
		return nil
	})
}

func (h *DaemonHost) startCopy(from, to string) (*libraryCopy, error) {
	id := rand.Text()
	if err := h.journal(pendingMove{From: from, To: to, Copy: id}); err != nil {
		return nil, err
	}
	return newLibraryCopy(from, to, id)
}

// cancelMove removes an unfinished copy and retires the journal. A journal
// that outlives a failed cleanup lets the next start try again.
func (h *DaemonHost) cancelMove(to string, copied *libraryCopy) error {
	if copied != nil {
		copied.close()
		if err := discardCopy(to, copied.id); err != nil {
			return err
		}
	} else if !isFolder(h.location()) {
		return errors.New("the renamed library is not back in its folder")
	}
	// Shutdown may have ended the host's context. The record must still settle.
	return editConfig(context.WithoutCancel(h.ctx), h.opts.DataDir, func(fields configFields) error {
		delete(fields, fieldMove)
		return nil
	})
}

func (h *DaemonHost) renameLibrary(from, to string) error {
	if err := h.journal(pendingMove{From: from, To: to}); err != nil {
		return err
	}
	return renameFolder(from, to)
}

func renameFolder(from, to string) error {
	source, src, err := vault.ExternalParent(from)
	if err != nil {
		return err
	}
	defer source.Close()
	target, dst, err := vault.ExternalParent(to)
	if err != nil {
		return err
	}
	defer target.Close()
	// Only an empty folder can be removed here.
	if !vault.PruneEmpty(target, dst) {
		return locations.ErrNotFolder
	}
	if err = filecommit.MoveNewBetween(source, src, target, dst); err != nil {
		return err
	}
	if err = errors.Join(vault.Sync(target), vault.Sync(source)); err != nil {
		return errors.Join(err, filecommit.MoveNewBetween(target, dst, source, src))
	}
	return nil
}

// switchLibrary is the single write that makes the new folder the library.
func (h *DaemonHost) switchLibrary(from, to string, copied bool) error {
	err := editConfig(h.ctx, h.opts.DataDir, func(fields configFields) error {
		fields.set(fieldLibrary, to)
		fields.set(fieldMoved, from)
		if copied {
			fields.set(fieldPrevious, from)
		}
		delete(fields, fieldMove)
		return nil
	})
	if err == nil {
		h.setLocation(to)
	}
	return err
}

// switchBack returns to the old folder after the new one failed to open.
func (h *DaemonHost) switchBack(original, from, to string, copied bool) error {
	ctx := context.WithoutCancel(h.ctx)
	if !copied {
		raw, err := json.Marshal(pendingMove{From: to, To: from})
		if err != nil {
			return err
		}
		if err = editConfig(ctx, h.opts.DataDir, func(fields configFields) error {
			fields[fieldMove] = raw
			return nil
		}); err != nil {
			return err
		}
		if err = renameFolder(to, from); err != nil {
			return err
		}
	}
	err := editConfig(ctx, h.opts.DataDir, func(fields configFields) error {
		fields.set(fieldLibrary, original)
		fields.set(fieldMoved, to)
		if copied {
			delete(fields, fieldPrevious)
		}
		delete(fields, fieldMove)
		return nil
	})
	if err == nil {
		h.setLocation(original)
	}
	return err
}

// movedFrom returns the folder this library left, until its records follow.
func (h *DaemonHost) movedFrom(ctx context.Context) (string, error) {
	fields, err := readConfig(ctx, h.opts.DataDir)
	if err != nil {
		return "", err
	}
	return fields.text(fieldMoved)
}

func (h *DaemonHost) settleMoved(ctx context.Context) error {
	return editConfig(ctx, h.opts.DataDir, func(fields configFields) error {
		delete(fields, fieldMoved)
		return nil
	})
}

// reopen retries a library whose folder was missing. With useDefault it goes
// back to the default folder instead.
func (h *DaemonHost) reopen(useDefault bool) (Status, error) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.ctx.Err() != nil || h.state.State != "failed" || h.state.Stage != stageMissing {
		return h.state, errors.New("已有操作正在进行")
	}
	if useDefault {
		if err := editConfig(h.ctx, h.opts.DataDir, func(fields configFields) error {
			fields.set(fieldLibrary, h.opts.DefaultLibrary)
			delete(fields, fieldMove)
			delete(fields, fieldMoved)
			return nil
		}); err != nil {
			return h.state, err
		}
		h.root = h.opts.DefaultLibrary
	} else {
		// An interrupted move may be decided now that its drive is back.
		root, err := selectLibrary(h.ctx, h.opts)
		if err != nil {
			return h.state, err
		}
		h.root = root
		if h.missingLibrary() {
			return h.state, errors.New("仍然找不到资料库文件夹")
		}
	}
	h.state = Status{State: "upgrading", Stage: "opening", Operation: rand.Text()}
	h.bus.Publish("upgrade", h.state)
	h.wait.Go(func() {
		if err := h.start(); err != nil {
			h.failed(err, false)
		}
	})
	return h.state, nil
}

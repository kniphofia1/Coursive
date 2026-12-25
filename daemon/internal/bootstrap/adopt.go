package bootstrap

import (
	"crypto/rand"
	"errors"
	"github.com/walkerkiller/coursive/daemon/internal/datasync"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
	"os"
	"path/filepath"
)

// The fixed pending sibling is only renamed once the generation has drained.
// A crash in the gap between the two renames recovers the original.
func (h *DaemonHost) recoverJoin() error {
	old := h.root + ".before-join"
	if _, e := os.Lstat(old); errors.Is(e, os.ErrNotExist) {
		return nil
	} else if e != nil {
		return e
	}
	if _, e := os.Lstat(h.root); errors.Is(e, os.ErrNotExist) {
		return os.Rename(old, h.root)
	} else if e != nil {
		return e
	}
	return os.Rename(old, old+"-"+rand.Text())
}

func (h *DaemonHost) adopt(c datasync.Candidate) error {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.state.State != "active" || h.ctx.Err() != nil {
		return datasync.ErrBusy
	}
	epoch := h.state.Epoch
	h.state.State = "upgrading"
	h.state.Stage = "joining"
	h.state.Operation = rand.Text()
	h.bus.Publish("upgrade", h.state)
	h.wait.Go(func() {
		if !h.quiesce() {
			os.RemoveAll(c.Root)
			return
		}
		e := h.installJoin(c, epoch+1)
		if e == nil {
			return
		}
		if _, err := os.Stat(h.root); err == nil {
			if err = h.activate(epoch+1, false, e.Error()); err == nil {
				return
			} else {
				e = errors.Join(e, err)
			}
		}
		h.failed(e, false)
	})
	return nil
}

func (h *DaemonHost) installJoin(c datasync.Candidate, epoch uint64) error {
	if c.Automatic && !(datasync.Roots{Library: h.root, Data: h.opts.DataDir}).Blank() {
		return datasync.ErrConfirmJoin
	}
	parent, e := os.OpenRoot(filepath.Dir(h.root))
	if e != nil {
		return e
	}
	defer parent.Close()
	base := filepath.Base(h.root)
	prior := base + ".before-join"
	cfg := filepath.Join(h.opts.DataDir, "sync.json")
	previous := cfg + ".before-join-" + rand.Text()
	moved := false
	if e = os.Rename(cfg, previous); e == nil {
		moved = true
	} else if !os.IsNotExist(e) {
		return e
	}
	restoreConfig := func() error {
		if moved {
			return os.Rename(previous, cfg)
		}
		if err := os.Remove(cfg); err != nil && !os.IsNotExist(err) {
			return err
		}
		return nil
	}
	if e = filecommit.MoveNew(parent, base, prior); e != nil {
		return errors.Join(e, restoreConfig())
	}
	if e = filecommit.MoveNew(parent, filepath.Base(c.Root), base); e == nil {
		if e = c.Connect(); e == nil {
			e = h.activate(epoch, true, "")
		}
		if e == nil {
			_ = os.Rename(h.root+".before-join", h.root+".before-join-"+rand.Text())
			return nil
		}
		if rollback := os.Rename(h.root, c.Root); rollback != nil {
			return errors.Join(e, rollback)
		}
	}
	return errors.Join(e, filecommit.MoveNew(parent, prior, base), restoreConfig())
}

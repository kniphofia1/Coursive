package bootstrap

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/datasync"
	"github.com/walkerkiller/coursive/daemon/internal/events"
	"github.com/walkerkiller/coursive/daemon/internal/upgrade"
)

type DaemonHost struct {
	ackTimeout                         time.Duration
	ctx                                context.Context
	opts                               Options
	root, base, ip, token, settingsKey string
	slot                               RuntimeSlot
	bus                                *events.Bus
	mu                                 sync.Mutex
	state                              Status
	ack                                chan bool
	wait                               sync.WaitGroup
}

type Status struct {
	State     string `json:"state"`
	Operation string `json:"operationId,omitempty"`
	LibraryID string `json:"libraryId"`
	Epoch     uint64 `json:"epoch"`
	Stage     string `json:"stage,omitempty"`
	Done      int    `json:"done"`
	Total     int    `json:"total"`
	Error     string `json:"error,omitempty"`
	Backup    bool   `json:"backup"`
	Verified  bool   `json:"verified"`
	// Repairs lists what the last upgrade fixed in the old library, while
	// its backup is retained.
	Repairs []upgrade.Repair `json:"repairs,omitempty"`
}

func identity(id string, epoch uint64) string { return fmt.Sprintf("%s:%d", id, epoch) }
func (h *DaemonHost) status() Status          { h.mu.Lock(); defer h.mu.Unlock(); return h.state }
func (h *DaemonHost) set(event string, update func(*Status)) {
	h.mu.Lock()
	defer h.mu.Unlock()
	update(&h.state)
	h.bus.Publish(event, h.state)
}
func (h *DaemonHost) progress(stage string, n, total int) {
	h.set("upgrade", func(s *Status) { s.Stage = stage; s.Done = n; s.Total = total })
}

func (h *DaemonHost) start() error {
	if err := os.MkdirAll(filepath.Dir(h.root), 0700); err != nil {
		return err
	}
	if err := h.recoverJoin(); err != nil {
		return err
	}
	if err := upgrade.Recover(h.root); err != nil {
		return err
	}
	if err := os.MkdirAll(h.root, 0700); err != nil {
		return err
	}
	inv, err := upgrade.Inspect(h.root)
	if err != nil {
		return err
	}
	if inv.Version == 4 {
		h.state = Status{State: "upgrading", Stage: "inventory", Operation: rand.Text()}
		h.wait.Go(func() { h.migrate(h.root, true) })
		return nil
	}
	return h.activate(1, false, "")
}

func (h *DaemonHost) activate(epoch uint64, rebuild bool, rollback string) error {
	g := newGeneration(h.ctx, epoch)
	if err := h.open(g, rebuild); err != nil {
		g.close()
		return err
	}
	backup := upgrade.HasBackup(h.root)
	var repairs []upgrade.Repair
	if backup {
		if l, err := upgrade.ReadLedger(h.root); err == nil {
			repairs = l.Repairs
		}
	}
	h.slot.install(g)
	h.set("library_switched", func(s *Status) {
		*s = Status{State: "active", LibraryID: g.id, Epoch: g.epoch, Verified: true, Backup: backup, Repairs: repairs}
		if rollback != "" {
			s.Error = rollback
			s.Stage = "rolled_back"
		}
	})
	return nil
}

func (h *DaemonHost) begin(source string) (Status, error) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.ctx.Err() != nil || (h.state.State != "active" && h.state.State != "failed") {
		return h.state, errors.New("已有操作正在进行")
	}
	startup := h.state.Epoch == 0
	if startup {
		source = h.root
	} else if !filepath.IsAbs(source) {
		return h.state, fs.ErrInvalid
	}
	h.state.State = "upgrading"
	h.state.Stage = "inventory"
	h.state.Error = ""
	h.state.Operation = rand.Text()
	h.state.Done, h.state.Total = 0, 0
	h.bus.Publish("upgrade", h.state)
	h.wait.Go(func() { h.migrate(source, startup) })
	return h.state, nil
}

// Use the prior local baseline when exactly one lineage is recorded.
// Multiple historical connections are ambiguous and must never be guessed.
func (h *DaemonHost) lineage(fallback string) string {
	entries, _ := os.ReadDir(h.opts.DataDir)
	found := ""
	for _, e := range entries {
		name := e.Name()
		if !strings.HasPrefix(name, "library-base-") || !strings.HasSuffix(name, ".json") || !e.Type().IsRegular() {
			continue
		}
		data, err := os.ReadFile(filepath.Join(h.opts.DataDir, name))
		var base struct{ Library string }
		if err == nil && json.Unmarshal(data, &base) == nil && base.Library != "" && name == "library-base-"+base.Library+".json" {
			if found != "" {
				return fallback
			}
			found = base.Library
		}
	}
	if found != "" {
		return found
	}
	return fallback
}

func (h *DaemonHost) prepare(source string, startup bool, peer *datasync.UpgradePeer) error {
	inv, err := upgrade.Inspect(source)
	if err != nil {
		return err
	}
	if inv.Version != 4 {
		return errors.New("请选择旧版资料库目录")
	}
	if startup {
		inv.LibraryID = h.lineage(inv.LibraryID)
		if peer != nil {
			inv.LibraryID = peer.ID()
		}
	} else {
		if _, err = upgrade.Preflight(h.ctx, source, h.root); err != nil {
			return err
		}
	}
	if err = upgrade.RetainShadow(h.root); err != nil {
		return err
	}
	var inputs upgrade.Inputs
	if startup {
		inputs.DataDir = h.opts.DataDir
	}
	_, err = inputs.Stage(h.ctx, source, h.root, inv.LibraryID, h.progress)
	return err
}

func (h *DaemonHost) quiesce() bool {
	ack := make(chan bool, 1)
	h.set("quiescing", func(s *Status) { s.State = "quiescing"; s.Stage = "quiescing"; h.ack = ack })
	timeout := h.ackTimeout
	if timeout <= 0 {
		timeout = 30 * time.Second
	}
	// Only an explicit flush acknowledgement authorizes a manual switch.
	var ready bool
	select {
	case ready = <-ack:
	case <-h.ctx.Done():
	case <-time.After(timeout):
	}
	if !ready || h.ctx.Err() != nil {
		// Retire this acknowledgement and publish rollback under one lock.
		h.failed(errors.New("客户端无法保存全部修改，已取消切换"), true)
		return false
	}
	h.set("upgrade", func(s *Status) { h.ack = nil; s.State = "switching"; s.Stage = "draining" })
	h.slot.Drain()
	return true
}

func (h *DaemonHost) migrate(source string, startup bool) {
	epoch := h.status().Epoch
	var peer *datasync.UpgradePeer
	if startup {
		h.progress("probe", 0, 1)
		var probeErr error
		peer, probeErr = h.peer()
		if probeErr != nil {
			h.failed(probeErr, false)
			return
		}
	}
	if err := h.prepare(source, startup, peer); err != nil {
		h.failed(err, !startup)
		return
	}
	var prior uint64
	var err error
	if startup {
		if peer != nil && peer.Native() {
			_, err = (upgrade.Inputs{DataDir: h.opts.DataDir}).Activate(h.ctx, h.root, h.progress, func(ctx context.Context, shadow string, l upgrade.Ledger) error {
				h.progress("reconciling", 0, 1)
				return peer.Join(ctx, shadow, replicationMap(l))
			})
		} else {
			_, err = (upgrade.Inputs{DataDir: h.opts.DataDir}).Activate(h.ctx, h.root, h.progress, nil)
		}
	} else {
		if !h.quiesce() {
			return
		}
		_, prior, err = upgrade.Replace(h.ctx, source, h.root, h.progress)
	}
	if err == nil {
		h.progress("opening", 0, 1)
		if err = h.activate(epoch+1, true, ""); err == nil {
			return
		}
		if e := upgrade.Restore(h.root, prior); e != nil {
			h.failed(errors.Join(err, e), false)
			return
		}
	}
	if !startup && h.ctx.Err() == nil {
		if e := h.activate(epoch+1, false, err.Error()); e == nil {
			return
		} else {
			err = errors.Join(err, e)
		}
	}
	h.failed(err, false)
}

func (h *DaemonHost) failed(err error, active bool) {
	h.set("upgrade", func(s *Status) {
		h.ack = nil
		s.Stage = "rolled_back"
		s.Error = err.Error()
		if active {
			s.State = "active"
		} else {
			s.State = "failed"
			s.Verified = false
		}
	})
}

package bootstrap

import (
	"context"
	"errors"
	"net"
	"os"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/datasync"
	"github.com/walkerkiller/coursive/daemon/internal/upgrade"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

func replicationMap(l upgrade.Ledger) *datasync.MigrationMap {
	plan := &datasync.MigrationMap{Library: l.LibraryID, Paths: map[string]datasync.Route{}}
	hashes := map[string]string{}
	sizes := map[string]int64{}
	for _, out := range l.Outputs {
		hashes[out.Name] = out.Hash
		sizes[out.Name] = out.Size
	}
	for _, in := range l.Inputs {
		path := "library/" + in.To
		if _, ok := (datasync.Roots{}).Abs(path); !ok {
			continue
		}
		if hash := hashes[in.To]; hash != "" {
			plan.Paths["library/"+in.Name] = datasync.Route{Target: path, Before: in.Hash, After: hash, Size: sizes[in.To]}
		}
	}
	return plan
}

func (h *DaemonHost) peer() (*datasync.UpgradePeer, error) {
	service := &datasync.Service{Roots: datasync.Roots{Library: h.root, Data: h.opts.DataDir}, AcquireFolder: h.opts.AcquireFolder, Unseal: vault.Unseal}
	ctx, cancel := context.WithTimeout(h.ctx, 12*time.Second)
	defer cancel()
	lineage := h.lineage("")
	peer, err := service.ProbeUpgrade(ctx, lineage)
	// A disconnected machine can repack from a known local baseline. A
	// lineage mismatch, unreadable manifest or bad digest always stops it.
	var network net.Error
	if lineage != "" && (errors.As(err, &network) || errors.Is(err, os.ErrNotExist)) {
		return nil, nil
	}
	return peer, err
}

func (h *DaemonHost) prepareReplication(service *datasync.Service) error {
	ledger, err := upgrade.ReadLedger(h.root)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	if ledger.LibraryID == "" || strings.ContainsAny(ledger.LibraryID, "/\\") {
		return errors.New("invalid lineage")
	}
	service.Mapping = replicationMap(ledger)
	_, err = service.AdoptJoinedBase()
	return err
}

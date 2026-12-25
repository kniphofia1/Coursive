package upgrade

import (
	"context"
	"os"

	"github.com/walkerkiller/coursive/daemon/internal/upgrade/internal/legacy"
)

// Inputs adds the local device's assistant transcripts to automatic startup.
// Manual import only consumes the directory the learner selected.
type Inputs struct{ DataDir string }

func (in Inputs) discover(ctx context.Context, root *os.Root, id string) (*legacy.Tree, func(), error) {
	return in.discoverProgress(ctx, root, id, nil)
}

func (in Inputs) discoverProgress(ctx context.Context, root *os.Root, id string, onFile func(int)) (*legacy.Tree, func(), error) {
	tree, err := legacy.DiscoverProgress(ctx, root, id, onFile)
	if err != nil {
		return nil, nil, err
	}
	if in.DataDir == "" {
		return tree, func() {}, nil
	}
	device, err := os.OpenRoot(in.DataDir)
	if err != nil {
		return nil, nil, err
	}
	if err = tree.AttachDevice(ctx, device); err != nil {
		device.Close()
		return nil, nil, err
	}
	return tree, func() { device.Close() }, nil
}

package vault

import (
	"crypto/rand"
	"errors"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
	"os"
	"path/filepath"
)

// Publish a sealed namespace or an install key. The temporary file must
// already be private before the first byte of secret material is written.
func publishSecret(root *os.Root, leaf string, data []byte, exclusive bool) error {
	if filepath.Base(leaf) != leaf || !filepath.IsLocal(leaf) {
		return os.ErrInvalid
	}
	temp := ".publish-" + rand.Text() + ".tmp"
	f, err := createSecret(root, temp)
	if err != nil {
		return err
	}
	defer root.Remove(temp)
	if _, err = f.Write(data); err == nil {
		err = f.Sync()
	}
	if err = errors.Join(err, f.Close()); err != nil {
		return err
	}
	if exclusive {
		return filecommit.MoveNew(root, temp, leaf)
	}
	return root.Rename(temp, leaf)
}

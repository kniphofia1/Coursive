// Package filecommit publishes complete files under a retained directory root.
package filecommit

import (
	"bytes"
	"crypto/rand"
	"errors"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
)

const tempPrefix, tempSuffix = ".publish-", ".tmp"

// IsPublicationTemp identifies the staging files owned by this publisher.
func IsPublicationTemp(name string) bool {
	token, ok := strings.CutPrefix(name, tempPrefix)
	if !ok {
		return false
	}
	token, ok = strings.CutSuffix(token, tempSuffix)
	return ok && len(token) >= 26 && strings.IndexFunc(token, func(r rune) bool {
		return (r < 'A' || r > 'Z') && (r < '2' || r > '7')
	}) < 0
}

// Replace stages content beside name and syncs and closes it before publication.
// The caller owns directory creation, conflict resolution and directory fsync.
func Replace(root *os.Root, name string, content io.Reader, mode fs.FileMode) error {
	return publish(root, name, content, mode, root.Rename)
}

// Create publishes complete content only if the destination is vacant.
func Create(root *os.Root, name string, content io.Reader, mode fs.FileMode) error {
	return publish(root, name, content, mode, func(from, to string) error {
		return MoveNew(root, from, to)
	})
}

func publish(root *os.Root, name string, content io.Reader, mode fs.FileMode, commit func(string, string) error) error {
	tmp := filepath.Join(filepath.Dir(name), tempPrefix+rand.Text()+tempSuffix)
	f, err := root.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_EXCL, mode)
	if err != nil {
		return err
	}
	defer root.Remove(tmp)
	_, err = io.Copy(f, content)
	if err == nil {
		err = f.Sync()
	}
	if err = errors.Join(err, f.Close()); err != nil {
		return err
	}
	return commit(tmp, name)
}

func PrivateBytes(root *os.Root, name string, data []byte) error {
	return Replace(root, name, bytes.NewReader(data), 0600)
}

// WriteFile adapts trusted host paths to the same publication contract.
func WriteFile(name string, data []byte, mode fs.FileMode) error {
	root, err := os.OpenRoot(filepath.Dir(name))
	if err != nil {
		return err
	}
	defer root.Close()
	return Replace(root, filepath.Base(name), bytes.NewReader(data), mode)
}

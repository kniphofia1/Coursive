package canvasfiles

import (
	"crypto/rand"
	"errors"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"io"
	"os"
)

const Directory = "study-parts"

func partsRoot(board *os.Root) (*os.Root, error) {
	st, err := board.Lstat(Directory)
	if err != nil {
		return nil, err
	}
	if !st.IsDir() {
		return nil, ErrInvalid
	}
	return board.OpenRoot(Directory)
}

// An explicitly initialized board can have a completely empty parts
// directory. Stray blobs without a manifest may be an incoming transfer.
func Empty(root *os.Root, dir string) (bool, error) {
	f, e := root.Open(dir + "/" + Directory)
	if errors.Is(e, os.ErrNotExist) {
		return true, nil
	}
	if e != nil {
		return false, e
	}
	defer f.Close()
	_, e = f.ReadDir(1)
	if errors.Is(e, io.EOF) {
		return true, nil
	}
	return false, e
}

func Current(board *os.Root) (View, error) {
	return Export(board, "")
}

func SaveCurrent(board *os.Root, token string, raw []byte) (View, error) {
	return saveCurrent(board, token, raw, "")
}

func SaveDeskChange(board *os.Root, token, decisionID string, raw []byte, patches ...DeskPatch) (View, error) {
	if decisionID == "" {
		return View{}, ErrInvalid
	}
	return saveCurrent(board, token, raw, decisionID, patches...)
}

func saveCurrent(board *os.Root, token string, raw []byte, decisionID string, patches ...DeskPatch) (View, error) {
	r, err := partsRoot(board)
	if errors.Is(err, os.ErrNotExist) && token == "" {
		return create(board, raw)
	}
	if err != nil {
		return View{}, err
	}
	defer r.Close()
	return save(r, View{Token: token}, raw, decisionID, patches...)
}

// Publish a new board only after its files and its first revision exist.
func create(board *os.Root, raw []byte) (View, error) {
	stage := ".study-parts-" + rand.Text()
	if err := vault.At(board).Mkdir(stage, 0700); err != nil {
		return View{}, err
	}
	defer vault.At(board).RemoveAll(stage)
	root, err := board.OpenRoot(stage)
	if err != nil {
		return View{}, err
	}
	view, err := Save(root, View{}, raw)
	if err = errors.Join(err, root.Close()); err != nil {
		return View{}, err
	}
	if err := vault.At(board).Rename(stage, Directory); err != nil {
		if _, statErr := board.Lstat(Directory); statErr == nil {
			return View{}, ErrConflict
		}
		return View{}, err
	}
	return view, nil
}

func Export(board *os.Root, revision string) (View, error) {
	r, err := partsRoot(board)
	if err != nil {
		return View{}, err
	}
	defer r.Close()
	return ReadAt(r, revision)
}

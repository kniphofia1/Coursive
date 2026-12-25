package vault

import (
	"crypto/sha256"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path"
	"runtime"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

// Directory opens each existing directory without following links.
func Directory(root *os.Root, rel string, create bool) (*os.Root, error) {
	if !fs.ValidPath(rel) || strings.ContainsAny(rel, "\\:\x00") {
		return nil, fs.ErrInvalid
	}
	current, err := root.OpenRoot(".")
	if err != nil || rel == "." {
		return current, err
	}
	for _, component := range strings.Split(rel, "/") {
		info, e := current.Lstat(component)
		if create && errors.Is(e, fs.ErrNotExist) {
			if e = current.Mkdir(component, 0700); e == nil || errors.Is(e, fs.ErrExist) {
				info, e = current.Lstat(component)
			}
		}
		if e == nil && !info.IsDir() {
			e = fs.ErrInvalid
		}
		if e != nil {
			current.Close()
			return nil, e
		}
		next, e := current.OpenRoot(component)
		current.Close()
		if e != nil {
			return nil, e
		}
		current = next
	}
	return current, nil
}

func Sync(dir *os.Root) error {
	if runtime.GOOS == "windows" {
		return nil
	}
	f, err := dir.Open(".")
	if err != nil {
		return err
	}
	defer f.Close()
	return f.Sync()
}

// Publish syncs both the bytes and the directory entry before returning.
func Publish(root *os.Root, rel string, data []byte) error {
	if !fs.ValidPath(rel) || rel == "." || strings.ContainsAny(rel, "\\:\x00") {
		return fs.ErrInvalid
	}
	dir, err := Directory(root, path.Dir(rel), false)
	if err != nil {
		return err
	}
	defer dir.Close()
	name := path.Base(rel)
	if info, e := dir.Lstat(name); e == nil {
		if !info.Mode().IsRegular() {
			return fs.ErrInvalid
		}
	} else if !errors.Is(e, fs.ErrNotExist) {
		return e
	}
	if err = filecommit.PrivateBytes(dir, name, data); err != nil {
		return err
	}
	return Sync(dir)
}

type Phase string

const (
	Prepared       Phase = "PREPARED"
	FilesCommitted Phase = "FILES_COMMITTED"
	Indexed        Phase = "INDEXED"
	Cleaned        Phase = "CLEANED"
)

type Entry struct {
	Path      string  `json:"path"`
	Existed   bool    `json:"existed"`
	Old       []byte  `json:"old,omitempty"`
	MoveTo    string  `json:"move_to,omitempty"`
	Rooted    bool    `json:"rooted,omitempty"`
	AfterHash *string `json:"after_hash,omitempty"`
}
type Journal struct {
	Phase           Phase   `json:"phase,omitempty"`
	Token           string  `json:"token"`
	BatchID         string  `json:"batch_id,omitempty"`
	CoursewareStage string  `json:"courseware_stage,omitempty"`
	Entries         []Entry `json:"entries"`
}

// Verify checks the final published image of each file. Staged directory
// moves have their own inventory and ownership checks at the caller.
func (j Journal) Verify(root *os.Root) error {
	seen := map[string]bool{}
	for i := len(j.Entries) - 1; i >= 0; i-- {
		e := j.Entries[i]
		rel := e.Path
		if e.MoveTo != "" {
			rel = e.MoveTo
		}
		if seen[rel] {
			continue
		}
		seen[rel] = true
		if e.AfterHash == nil {
			if e.MoveTo == "" && j.Phase != "" {
				return fmt.Errorf("missing postimage for %q", rel)
			}
			continue
		}
		if err := verifyImage(root, rel, *e.AfterHash); err != nil {
			return fmt.Errorf("postimage %q: %w", rel, err)
		}
	}
	return nil
}

func verifyImage(root *os.Root, rel, want string) error {
	if !fs.ValidPath(rel) || strings.ContainsAny(rel, "\\:\x00") {
		return fs.ErrInvalid
	}
	dir, err := Directory(root, path.Dir(rel), false)
	if err != nil {
		if want == "" && errors.Is(err, fs.ErrNotExist) {
			return nil
		}
		return err
	}
	defer dir.Close()
	name := path.Base(rel)
	info, err := dir.Lstat(name)
	if want == "" && errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	if want == "" || !info.Mode().IsRegular() {
		return fs.ErrInvalid
	}
	f, err := dir.Open(name)
	if err != nil {
		return err
	}
	defer f.Close()
	hash := sha256.New()
	if _, err = io.Copy(hash, f); err != nil {
		return err
	}
	if fmt.Sprintf("%x", hash.Sum(nil)) != want {
		return errors.New("content hash mismatch")
	}
	return nil
}

// Advance publishes one durable transition. A failed write leaves the
// in-memory phase unchanged, allowing retry with the same preimages.
func (j *Journal) Advance(root *os.Root, next Phase, persist func(Journal) error) error {
	switch {
	case j.Phase == Prepared && next == FilesCommitted:
		if err := j.Verify(root); err != nil {
			return err
		}
	case j.Phase == FilesCommitted && next == Indexed, j.Phase == Indexed && next == Cleaned:
	default:
		return fmt.Errorf("unexpected journal transition %q to %q", j.Phase, next)
	}
	updated := *j
	updated.Phase = next
	if err := persist(updated); err != nil {
		return err
	}
	*j = updated
	return nil
}

package legacy

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/canvasfiles"
	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

// Original returns the selected document and the single-file predecessor,
// if both survive. The latter must be saved as an independent draft.
func (t *Tree) Original(b *Board) (canvasfiles.View, []byte, error) {
	dir, err := vault.Directory(t.Root, b.Dir, false)
	if err != nil {
		return canvasfiles.View{}, nil, err
	}
	defer dir.Close()
	v, err := canvasfiles.Current(dir)
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		return v, nil, err
	}
	if v.Incomplete {
		return v, nil, canvasfiles.ErrIncomplete
	}
	raw, e := dir.ReadFile("study-canvas.json")
	if e != nil && !errors.Is(e, fs.ErrNotExist) {
		return v, nil, e
	}
	if len(raw) > canvasfiles.DocumentLimit {
		return v, nil, canvasfiles.ErrInvalid
	}
	if len(v.Heads) == 0 {
		v.Document = raw
		raw = nil
	}
	return v, raw, nil
}

func (t *Tree) WriteBoard(ctx context.Context, dst *os.Root, b *Board) error {
	s := t.Owners[b.Dir]
	dir := b.Canvas.Dir(*s)
	parts, err := vault.Directory(dst, dir+"/study-parts", true)
	if err != nil {
		return err
	}
	defer parts.Close()
	v, draft, err := t.Original(b)
	if err != nil {
		return err
	}
	if len(draft) > 0 {
		data, err := t.Rewrite(b, draft)
		if err != nil {
			return err
		}
		if err = t.saveDraft(dst, dir, data); err != nil {
			return err
		}
	}
	switch {
	case len(v.Heads) > 0:
		from, e := vault.Directory(t.Root, b.Dir+"/study-parts", false)
		if e != nil {
			return e
		}
		defer from.Close()
		b.Canvas.Revisions, err = canvasfiles.Repack(ctx, from, parts, func(key string, raw []byte) ([]byte, error) {
			if strings.HasPrefix(key, "bodies/") {
				text, e := t.RewriteText(b, string(raw))
				return []byte(text), e
			}
			if strings.HasPrefix(key, "ink/") || strings.HasPrefix(key, "orders/") {
				return raw, nil
			}
			return t.Rewrite(b, raw)
		})
	case v.Document != nil:
		data, e := t.Rewrite(b, v.Document)
		if e != nil {
			return e
		}
		_, err = canvasfiles.SaveRevision(parts, canvasfiles.View{}, data, b.Canvas.Updated)
	}
	if err != nil {
		return fmt.Errorf("canvas %q: %w", b.Canvas.ID, err)
	}
	return spaces.Write(dst, dir+"/canvas.json", b.Canvas)
}

func (t *Tree) saveDraft(dst *os.Root, dir string, data []byte) error {
	d, err := vault.Directory(dst, dir+"/drafts", true)
	if err != nil {
		return err
	}
	defer d.Close()
	return vault.Publish(d, "recovered.json", data)
}

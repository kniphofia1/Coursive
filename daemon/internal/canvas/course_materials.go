package canvas

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

func childMaterialDirectory(root *os.Root, name string) (*os.Root, error) {
	if err := vault.At(root).Mkdir(name, 0700); err != nil && !errors.Is(err, os.ErrExist) {
		return nil, err
	}
	return OpenMaterialDirectory(root, name)
}

func (l *Service) RegisterMaterial(ctx context.Context, space spaces.Space, rel string) (spaces.Material, error) {
	if !strings.HasPrefix(rel, "materials/") || !ValidMaterialPath(rel, false) {
		return spaces.Material{}, ErrStudyInvalid
	}
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return spaces.Material{}, err
	}
	defer root.Close()
	hash, n, err := vault.Digest(ctx, root, space.Dir()+"/"+rel)
	if err != nil {
		return spaces.Material{}, err
	}
	g := l.Native.Snapshot()
	m := spaces.Material{SpaceID: space.ID, ID: spaces.Key(g.Format.LibraryID, "material", space.ID+"/"+rel), Hash: hash, Size: n, Path: rel}
	err = l.Native.UpdateSpace(root, space.ID, func(s *spaces.Space) error {
		for i, old := range s.Materials {
			if old.Path == rel {
				m.ID = old.ID
				s.Materials[i] = m
				return nil
			}
		}
		s.Materials = append(s.Materials, m)
		return nil
	})
	return m, err
}

func readMaterialReceipt(root *os.Root, name string, dest any) error {
	file, err := OpenRootedRegularFile(root, name)
	if err != nil {
		return err
	}
	defer file.Close()
	data, err := io.ReadAll(io.LimitReader(file, (1<<20)+1))
	if err != nil {
		return err
	}
	if len(data) > 1<<20 {
		return ErrStudyLimit
	}
	return json.Unmarshal(data, dest)
}

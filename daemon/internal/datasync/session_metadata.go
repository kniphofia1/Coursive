package datasync

import (
	"context"
	"encoding/json"
	"errors"
	"maps"
	"os"
	"path/filepath"
	"reflect"

	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

const sessionIndexRelative = "agent/sessions-meta.json"

type SessionKind struct {
	Kind     string `json:"kind"`
	CourseID string `json:"course_id,omitempty"`
}

func (s *Service) sessionIndexPath() string {
	return filepath.Join(s.Roots.Data, filepath.FromSlash(sessionIndexRelative))
}

func (s *Service) readSessionIndex() (map[string]map[string]any, bool, error) {
	path := s.sessionIndexPath()
	if err := safeWorkingPath(path, s.Roots.Data); err != nil {
		return nil, false, err
	}
	meta, err := ReadFolderSessionMetadata(path)
	if errors.Is(err, os.ErrNotExist) {
		return map[string]map[string]any{}, false, nil
	}
	return meta, err == nil, err
}

// The caller holds the operation gate, as do backup restore and sync replacement.
func (s *Service) writeSessionIndex(meta map[string]map[string]any) error {
	b, err := json.Marshal(meta)
	if err != nil {
		return err
	}
	if int64(len(b)) > folderRecordLimit {
		return errors.New("会话索引超过 32 MiB")
	}
	dest := s.sessionIndexPath()
	if err := os.MkdirAll(filepath.Dir(dest), 0700); err != nil {
		return err
	}
	return filecommit.WriteFile(dest, b, 0600)
}

// EditSessionKind commits one Node-requested change against the current disk
// index. A nil kind forgets the ID without touching transcript bytes.
func (s *Service) EditSessionKind(ctx context.Context, id string, kind *SessionKind) error {
	return s.WaitForLibraryWrite(ctx, func() error {
		meta, _, err := s.readSessionIndex()
		if err != nil {
			return err
		}
		if kind == nil {
			if _, exists := meta[id]; !exists {
				return nil
			}
			delete(meta, id)
		} else {
			if meta[id]["kind"] == "canvas" {
				return ErrSessionOwner
			}
			next := maps.Clone(meta[id])
			if next == nil {
				next = map[string]any{}
			}
			next["kind"] = kind.Kind
			if kind.CourseID == "" {
				delete(next, "course_id")
			} else {
				next["course_id"] = kind.CourseID
			}
			if reflect.DeepEqual(meta[id], next) {
				return nil
			}
			meta[id] = next
		}
		return s.writeSessionIndex(meta)
	})
}

// SessionOwners contains run classification and pending canvas grants.
// The Space graph is authoritative for existing conversations.
func (s *Service) SessionOwners(ctx context.Context) (map[string]map[string]any, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	meta, _, err := s.readSessionIndex()
	return meta, err
}

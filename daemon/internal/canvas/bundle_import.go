package canvas

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"maps"
	"os"
	"path"
	"slices"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvasbundle"
	"github.com/walkerkiller/coursive/daemon/internal/canvasfiles"
	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

// ImportCanvasBundle builds the document, chat trees and any missing media
// in a private directory. Only a verified extraction reaches the catalog.
func (l *Service) ImportCanvasBundle(ctx context.Context, r io.ReaderAt, size int64) (CanvasSummary, error) {
	var empty CanvasSummary
	root, e := os.OpenRoot(l.Root)
	if e != nil {
		return empty, e
	}
	defer root.Close()
	g := l.Native.Snapshot()
	s := g.Personal()
	id := StudyID()
	stage := s.Dir() + "/.incoming/" + id
	dir, e := vault.Directory(root, stage, true)
	if e != nil {
		return empty, e
	}
	defer vault.At(root).RemoveAll(stage)
	defer dir.Close()
	manifest, e := canvasbundle.Extract(dir, r, size)
	if e != nil {
		return empty, fmt.Errorf("%w：%v", ErrStudyInvalid, e)
	}
	b := g.Format.NewCanvas(s, id, strings.TrimSpace(manifest.Title))
	b.Created = time.Now().Unix()
	b.Updated = b.Created
	if b.Title == "" || len(b.Title) > 512 {
		return empty, ErrStudyInvalid
	}
	in := spaces.Installation{Base: g, Board: b, Stage: stage, NewFiles: map[string]spaces.Material{}}
	paths := spaces.NewMaterialPaths(s)
	byHash := map[string]spaces.Material{}
	members := map[string]spaces.Material{}
	allowed := map[string]bool{}
	for _, m := range s.Materials {
		byHash[m.Hash] = m
	}
	names := slices.Sorted(maps.Keys(manifest.Files))
	for _, name := range names {
		if !strings.HasPrefix(name, "assets/") || strings.HasPrefix(name, "assets/attachments/") {
			continue
		}
		if err := ctx.Err(); err != nil {
			return empty, err
		}
		digest := manifest.Files[name]
		m, exists := byHash[digest]
		if exists {
			if _, published := g.Materials[m.ID]; published && !allowed[m.Path] {
				h, n, e := vault.Digest(ctx, root, s.Dir()+"/"+m.Path)
				if e != nil {
					return empty, e
				}
				if h != digest || n != m.Size {
					return empty, ErrStudyConflict
				}
			}
		} else {
			mid := spaces.Key(g.Format.LibraryID, "material-content", s.ID+"/"+digest)
			info, e := dir.Lstat(name)
			if e != nil {
				return empty, e
			}
			leaf := path.Base(name)
			if !ValidMaterialPath(leaf, false) || len(leaf) > 225 {
				return empty, ErrStudyInvalid
			}
			m = spaces.Material{ID: mid, SpaceID: s.ID, Path: paths.Allocate("", leaf, digest), Hash: digest, Size: info.Size()}
			in.NewFiles[stage+"/"+name] = m
			byHash[digest] = m
		}
		members[name] = m
		allowed[m.Path] = true
	}
	rewrite := func(field, v string) (string, error) {
		if pathField(field) && strings.HasPrefix(v, "assets/") {
			if strings.HasPrefix(v, "assets/attachments/") && manifest.Files[v] != "" {
				return b.Dir(s) + "/study-assets/" + strings.TrimPrefix(v, "assets/"), nil
			}
			m, ok := members[v]
			if !ok {
				return "", ErrStudyInvalid
			}
			return m.Path, nil
		}
		switch field {
		case "materialId":
			return members[v].ID, nil
		case "spaceId":
			return s.ID, nil
		case "canvasId", "workspace_id":
			if v == bundleSelf {
				return b.ID, nil
			}
		case "context_scope":
			return "selected", nil
		}
		return v, nil
	}
	raw, e := ReadCanvasJSON(dir, "document.json", StudyDocumentLimit)
	if e != nil {
		return empty, e
	}
	raw, e = remapJSON(raw, rewrite)
	if e != nil {
		return empty, e
	}
	var d StudyDocument
	if json.Unmarshal(raw, &d) != nil {
		return empty, ErrStudyInvalid
	}
	d.Revision, d.BaseHash, d.DeskDecisions, d.AppliedRuns = 1, "", nil, nil
	for _, card := range d.Objects {
		if card.OriginalPath != "" || card.SourceLectureID != "" || card.Generation == "linked-note" {
			return empty, ErrStudyInvalid
		}
		for _, a := range card.Sources {
			if a.WorkspaceID != "" && a.WorkspaceID != id {
				return empty, ErrStudyInvalid
			}
		}
	}
	if e = ValidateStudyMaterials(d, root, b.Dir(s), true, allowed); e != nil {
		return empty, e
	}
	for _, name := range names {
		if err := ctx.Err(); err != nil {
			return empty, err
		}
		switch {
		case strings.HasPrefix(name, "conversations/"):
			raw, e := ReadCanvasJSON(dir, name, StudyDocumentLimit)
			if e != nil {
				return empty, e
			}
			data, e := remapJSON(raw, rewrite)
			if e != nil {
				return empty, e
			}
			var tree StudyConversation
			if json.Unmarshal(data, &tree) != nil || !ValidStudyID(tree.ID) {
				return empty, ErrStudyInvalid
			}
			chat := spaces.Conversation{ID: tree.ID, SpaceID: s.ID, CanvasID: id, Kind: "canvas"}
			folder := "chats/" + chat.Key(g.Format)
			if e = spaces.Write(dir, folder+"/conversation.json", chat); e != nil {
				return empty, e
			}
			if e = vault.Publish(dir, folder+"/tree.json", data); e != nil {
				return empty, e
			}
			in.Chats = append(in.Chats, chat)
		case strings.HasPrefix(name, "assets/attachments/"):
			to := "board/study-assets/" + strings.TrimPrefix(name, "assets/")
			if path.Ext(name) != ".json" {
				if e = vault.Stage(ctx, dir, name, dir, to, false); e != nil {
					return empty, e
				}
				continue
			}
			data, e := ReadCanvasJSON(dir, name, StudyAttachmentLimit)
			if e != nil {
				return empty, e
			}
			data, e = remapJSON(data, rewrite)
			if e != nil {
				return empty, e
			}
			if e = spaces.Write(dir, to, json.RawMessage(data)); e != nil {
				return empty, e
			}
		}
	}
	if raw, e := ReadCanvasJSON(dir, "memory.json", CanvasMemoryLimit); e == nil {
		var m CanvasMemory
		if json.Unmarshal(raw, &m) != nil || m.SchemaVersion != 1 {
			return empty, ErrStudyInvalid
		}
		if ProjectCanvasMemory(&m, d); len(m.Cards) > 0 {
			m.Revision, m.Clusters = 0, nil
			if e = spaces.Write(dir, "board/"+CanvasMemoryFile, m); e != nil {
				return empty, e
			}
		}
	} else if !errors.Is(e, os.ErrNotExist) {
		return empty, e
	}
	if e = spaces.Write(dir, "board/canvas.json", b); e != nil {
		return empty, e
	}
	board, e := vault.Directory(dir, "board", false)
	if e != nil {
		return empty, e
	}
	raw, e = json.Marshal(d)
	if e == nil {
		_, e = canvasfiles.SaveCurrent(board, "", raw)
	}
	board.Close()
	if e != nil {
		return empty, e
	}
	if e = l.Native.Install(ctx, root, in); e != nil {
		return empty, e
	}
	unlock := l.Entities.Acquire(l.boardKey(id))
	l.published(root, id, nil)
	unlock()
	summary, err := l.CanvasSummaryOf(ctx, id)
	summary.BundleMode = manifest.Mode
	return summary, err
}

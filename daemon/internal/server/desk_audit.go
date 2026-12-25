package server

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"
	"unicode"

	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

const (
	deskAuditLimit  = 2048
	deskAuditWindow = 30 * 24 * time.Hour
)

type deskAuditEntry struct {
	Time    time.Time `json:"time"`
	Action  string    `json:"action"`
	Target  string    `json:"target"`
	Result  string    `json:"result"`
	Summary string    `json:"summary,omitempty"`
}

type deskAudit struct {
	mu    sync.Mutex
	path  string
	rows  []deskAuditEntry
	dirty bool
}

func (a *deskAudit) open(path string) error {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.path, a.rows, a.dirty = path, nil, false
	f, err := a.file(os.O_RDONLY)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	defer f.Close()
	if st, err := f.Stat(); err != nil {
		return err
	} else if st.Size() > 16<<20 {
		return errors.New("操作记录超过读取上限")
	}
	scanner := bufio.NewReader(f)
	for {
		line, err := scanner.ReadBytes('\n')
		if err == io.EOF {
			a.dirty = len(line) != 0
			break
		}
		if err != nil {
			return err
		}
		var e deskAuditEntry
		if err := json.Unmarshal(line, &e); err != nil {
			return err
		}
		a.rows = append(a.rows, e)
	}
	return a.maintain(time.Now())
}

// Open relative to the private runtime directory and verify the actual handle
// before reading or appending. Never follow a link to another runtime file.
func (a *deskAudit) file(flags int) (*os.File, error) {
	root, err := os.OpenRoot(filepath.Dir(a.path))
	if err != nil {
		return nil, err
	}
	defer root.Close()
	name := filepath.Base(a.path)
	info, err := root.Lstat(name)
	if errors.Is(err, os.ErrNotExist) && flags&os.O_CREATE != 0 {
		return root.OpenFile(name, flags|os.O_EXCL, 0600)
	}
	if err != nil {
		return nil, err
	}
	if !info.Mode().IsRegular() {
		return nil, errors.New("操作记录不是普通文件")
	}
	f, err := root.OpenFile(name, flags, 0600)
	if err != nil {
		return nil, err
	}
	actual, err := f.Stat()
	if err != nil || !os.SameFile(info, actual) {
		f.Close()
		return nil, errors.New("操作记录文件已变更")
	}
	return f, nil
}

// Ordinary writes append one row. Rewrite atomically only for retention,
// interrupted tails or recovery from an unsuccessful append.
func (a *deskAudit) maintain(now time.Time) error {
	old := len(a.rows)
	cutoff := now.Add(-deskAuditWindow)
	a.rows = slices.DeleteFunc(a.rows, func(e deskAuditEntry) bool { return e.Time.Before(cutoff) })
	if len(a.rows) > deskAuditLimit {
		a.rows = slices.Clone(a.rows[len(a.rows)-deskAuditLimit*3/4:])
	}
	if old == len(a.rows) && !a.dirty {
		return nil
	}
	a.dirty = true
	var data bytes.Buffer
	enc := json.NewEncoder(&data)
	for _, e := range a.rows {
		if err := enc.Encode(e); err != nil {
			return err
		}
	}
	if err := filecommit.WriteFile(a.path, data.Bytes(), 0600); err != nil {
		return err
	}
	a.dirty = false
	return nil
}

func (a *deskAudit) record(action, target, result, summary string) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.path == "" {
		return
	}
	now := time.Now().UTC()
	row := deskAuditEntry{now, action, target, result, summary}
	a.rows = append(a.rows, row)
	if a.dirty || len(a.rows) > deskAuditLimit || a.rows[0].Time.Before(now.Add(-deskAuditWindow)) {
		if err := a.maintain(now); err != nil {
			slog.Error("desk audit retention", "error", err)
		}
		return
	}
	f, err := a.file(os.O_WRONLY | os.O_APPEND | os.O_CREATE)
	if err == nil {
		err = json.NewEncoder(f).Encode(row)
		if err == nil {
			err = f.Sync()
		}
		err = errors.Join(err, f.Close())
	}
	if err != nil {
		a.dirty = true
		slog.Error("desk audit append", "error", err)
	}
}

func (a *deskAudit) entries() ([]deskAuditEntry, error) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if err := a.maintain(time.Now()); err != nil {
		return nil, err
	}
	rows := append([]deskAuditEntry{}, a.rows...)
	slices.Reverse(rows)
	return rows, nil
}

// Only local basenames and counts enter the history. Never serialize the tool
// arguments: they can contain note text, credentials, and absolute paths.
func actionAuditSummary(a *appAction) string {
	var q deskFolderInput
	switch a.Name {
	case "import_materials":
		if json.Unmarshal(a.Input, &q) != nil {
			return ""
		}
		var names []string
		for _, path := range q.Paths[:min(5, len(q.Paths))] {
			names = append(names, auditBasename(path))
		}
		return fmt.Sprintf("%d 个文件 · %s", len(q.Paths), strings.Join(names, "、"))
	case "request_lecture_transcribe", "request_lecture_download", "request_material_prepare", "propose_schedule":
		var task studyTaskInput
		if json.Unmarshal(a.Input, &task) != nil {
			return ""
		}
		switch a.Name {
		case "request_lecture_transcribe":
			return fmt.Sprintf("%d 个课次 · 仅本地转写", len(task.Lectures))
		case "request_lecture_download":
			return fmt.Sprintf("%d 个课次 · %d 类资料", len(task.Lectures), len(task.Kinds))
		case "request_material_prepare":
			return task.Action + " · " + auditBasename(task.Path)
		default:
			return task.Kind + " · " + task.Date
		}
	case "create_canvas":
		var q lifecycleInput
		if json.Unmarshal(a.Input, &q) == nil && q.Open != nil && !*q.Open {
			return "仅创建"
		}
		return "创建并打开"
	case "organize_folder":
		if json.Unmarshal(a.Input, &q) == nil {
			return fmt.Sprintf("%d 项整理操作", len(q.Ops))
		}
	}
	return ""
}

func auditBasename(path string) string {
	raw := filepath.Base(strings.ReplaceAll(path, "\\", "/"))
	name := []rune(strings.Map(func(r rune) rune {
		if unicode.IsControl(r) || unicode.Is(unicode.Cf, r) {
			return -1
		}
		return r
	}, raw))
	return string(name[:min(64, len(name))])
}

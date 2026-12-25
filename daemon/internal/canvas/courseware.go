package canvas

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/canvasfiles"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

// pageIndex maps MinerU content blocks to their zero-based pages.
type PageIndex []struct {
	Type string `json:"type"`
	Text string `json:"text"`
	Img  string `json:"img_path"`
	Page int    `json:"page_idx"`
}

// A zero limit reads the entire file.
func ReadMaterialBytes(ctx context.Context, f *os.File, limit int64) ([]byte, error) {
	reader := CourseFileReader{Ctx: ctx, File: f}
	if limit == 0 {
		return io.ReadAll(reader)
	}
	st, err := f.Stat()
	if err != nil {
		return nil, err
	}
	if st.Size() > limit {
		return nil, ErrStudyLimit
	}
	b, err := io.ReadAll(io.LimitReader(reader, limit+1))
	if err == nil && int64(len(b)) > limit {
		return nil, ErrStudyLimit
	}
	return b, err
}

// ParseInfo records the MinerU result of one courseware file.
type ParseInfo struct {
	State string `json:"state"` // done | failed
	Pages int    `json:"pages,omitempty"`
	MD    string `json:"md,omitempty"` // library path of full.md
	Mode  string `json:"mode,omitempty"`
	Error string `json:"error,omitempty"`
	At    int64  `json:"at"`
}

type CoursewareMeta struct {
	Name          string     `json:"name"`
	Uploaded      bool       `json:"uploaded,omitempty"`
	Parse         *ParseInfo `json:"parse,omitempty"`
	ParseInput    string     `json:"parse_input_sha256,omitempty"`
	PreviousPaths []string   `json:"previous_paths,omitempty"`
}

// ParsedDir is where a courseware file's Markdown and images go.
func ParsedDir(rel string) string { return rel + ".parsed" }

var ErrCoursewareUnparsed = errors.New("这个课件还没有解析")

var ErrCoursewareUnverified = fmt.Errorf("%w：历史解析缺少原件版本，请在课件菜单中重新解析", ErrStudyConflict)

var ErrCoursewareStale = fmt.Errorf("%w：课件原件已变化，请重新解析", ErrStudyConflict)

func (m CoursewareMeta) parsedMarkdownPath(original string) (string, error) {
	if m.Parse == nil || m.Parse.State != "done" {
		return "", ErrCoursewareUnparsed
	}
	rel := m.Parse.MD
	if !canvasfiles.PortablePath(rel) || !strings.HasPrefix(rel, ParsedDir(original)+"/") {
		return "", ErrStudyInvalid
	}
	return rel, nil
}

func (m CoursewareMeta) OpenVerifiedMarkdown(root *os.Root, original string) (*os.File, error) {
	rel, err := m.parsedMarkdownPath(original)
	if err != nil {
		return nil, err
	}
	return CourseFileOpen(root, rel)
}

// OpenParsedMarkdown opens a derivative verified against its registered original.
// The caller owns the returned file.
func (m CoursewareMeta) OpenParsedMarkdown(ctx context.Context, root *os.Root, original string) (*os.File, string, error) {
	f, err := m.OpenVerifiedMarkdown(root, original)
	if err != nil {
		return nil, "", err
	}
	input, err := m.checkParseInput(ctx, root, original)
	if err != nil {
		f.Close()
		return nil, "", err
	}
	return f, input, nil
}

func (m CoursewareMeta) checkParseInput(ctx context.Context, root *os.Root, original string) (string, error) {
	if m.ParseInput == "" {
		return "", ErrCoursewareUnverified
	}
	hash, _, err := CourseFileVersion(ctx, root, original)
	if err != nil {
		return "", err
	}
	if hash != m.ParseInput {
		return "", ErrCoursewareStale
	}
	return hash, nil
}

// readPageIndex inspects the derivative directory independently of the Markdown.
// A unique readable sidecar contributes its raw bytes to study fingerprints even
// when it cannot establish a page.
func (m CoursewareMeta) readPageIndex(ctx context.Context, root *os.Root, original string, limit int64) (PageIndex, []byte) {
	rel, err := m.parsedMarkdownPath(original)
	if err != nil {
		return nil, nil
	}
	dir := path.Dir(rel)
	if CheckedStudyDir(root, dir, false) != nil {
		return nil, nil
	}
	entries, err := fs.ReadDir(root.FS(), dir)
	if err != nil {
		return nil, nil
	}
	var indexName string
	for _, entry := range entries {
		if name := entry.Name(); strings.HasSuffix(name, "content_list.json") {
			if indexName != "" {
				return nil, nil
			}
			indexName = name
		}
	}
	if indexName == "" {
		return nil, nil
	}
	f, err := CourseFileOpen(root, path.Join(dir, indexName))
	if err != nil {
		return nil, nil
	}
	defer f.Close()
	raw, err := ReadMaterialBytes(ctx, f, limit)
	if err != nil {
		return nil, nil
	}
	var pages PageIndex
	if json.Unmarshal(raw, &pages) != nil {
		return nil, raw
	}
	return pages, raw
}

func CoursewareInfo(a store.Asset) CoursewareMeta {
	var m CoursewareMeta
	json.Unmarshal(a.Meta, &m)
	if m.Name == "" {
		m.Name = filepath.Base(a.Path)
	}
	return m
}

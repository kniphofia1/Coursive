package datasync

import (
	"bytes"
	dp "github.com/walkerkiller/coursive/daemon/internal/displayprofile"

	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
)

const (
	folderObjectLimit int64 = 4 << 30
	folderStageLimit  int64 = 8 << 30
	folderRecordLimit int64 = 32 << 20
)

// Bound the complete incoming generation, including conflict backups, before
// opening objects. Hash aliases must agree on size and count only once.
func validateFolderTransfer(entries map[string]folderEntry, local map[string]string) error {
	sizes := map[string]int64{}
	counted := map[string]bool{}
	var total int64
	add := func(e Entry, needed bool, limit int64) error {
		if e.Size < 0 || e.Size > limit {
			return fmt.Errorf("同步对象大小无效或超过 %d MiB，请缩小同步范围", limit>>20)
		}
		if len(e.Hash) != 64 {
			return errors.New("文件哈希无效")
		}
		if _, err := hex.DecodeString(e.Hash); err != nil {
			return errors.New("文件哈希无效")
		}
		if old, ok := sizes[e.Hash]; ok {
			if old != e.Size {
				return errors.New("相同同步对象的大小不一致")
			}
		}
		sizes[e.Hash] = e.Size
		if needed && !counted[e.Hash] {
			if e.Size > folderStageLimit-total {
				return errors.New("本轮同步暂存量超过 8 GiB，请缩小同步范围或关闭媒体同步")
			}
			total += e.Size
			counted[e.Hash] = true
		}
		return nil
	}
	for p, v := range entries {
		limit := folderObjectLimit
		name := filepath.Base(p)
		if strings.HasPrefix(p, "data/"+blobs) || strings.Contains(p, "/study-assets/chat-attachments/") {
			limit = 20 << 20
			if v.Deleted == 0 && name != v.Hash {
				return errors.New("附件内容与标识不一致")
			}
		}
		if strings.HasPrefix(p, "data/profile/") {
			limit = dp.Limit(name)
			if name != dp.Document && v.Deleted == 0 && !strings.HasPrefix(name, "avatar-"+v.Hash+".") {
				return errors.New("头像名称与内容哈希不匹配")
			}
		}
		if name == "space.json" || name == "canvas.json" || name == "conversation.json" || name == "metadata.json" || strings.Contains(p, "/quizzes/") {
			limit = folderRecordLimit
		}
		if strings.Contains(p, "/materials/learning-events/") && tutorEventName.MatchString(name) {
			limit = folderRecordLimit
			if v.Deleted == 0 && name != v.Hash+".json" {
				return errors.New("伴学保存点与内容哈希不匹配")
			}
			for _, op := range v.Frontier {
				if op.Hash == v.Hash && op.Deleted == 0 {
					continue
				}
				return errors.New("不可变伴学保存点出现内容冲突")
			}
		}
		if strings.HasPrefix(p, "data/agent/bot/memory/courses/") && strings.HasSuffix(p, ".md") {
			limit = 16 * 1024
		}
		if strings.HasPrefix(p, "data/agent/bot/memory/courses/") && strings.HasSuffix(p, ".md.edited") {
			limit = 32
		}
		if v.Deleted == 0 {
			if err := add(v.Entry, v.Hash != local[p], limit); err != nil {
				return err
			}
		}
		for _, op := range v.Frontier {
			a := op.Entry
			if a.Deleted != 0 {
				continue
			}
			if err := add(a, true, limit); err != nil {
				return err
			}
		}
	}
	return nil
}

// ReadFolderIndex reads a bounded JSON object, preserving missing-file errors.
func ReadFolderIndex(p string, v any) (err error) {
	defer func() {
		if err != nil {
			err = fmt.Errorf("读取同步索引 %s：%w", p, err)
		}
	}()
	f, err := os.Open(p)
	if err != nil {
		return err
	}
	defer f.Close()
	b, err := io.ReadAll(io.LimitReader(f, folderRecordLimit+1))
	if err != nil {
		return err
	}
	if int64(len(b)) > folderRecordLimit {
		return errors.New("同步索引文档超过 32 MiB")
	}
	b = bytes.TrimSpace(b)
	if len(b) == 0 || b[0] != '{' {
		return errors.New("同步索引必须是 JSON 对象，不能是 null 或数组")
	}
	if !json.Valid(b) {
		return errors.New("同步索引文档格式无效")
	}
	decoder := json.NewDecoder(bytes.NewReader(b))
	decoder.UseNumber()
	return decoder.Decode(v)
}

// ReadFolderSessionMetadata rejects missing/null entries instead of treating
// a damaged ownership index as instructions to release sessions.
func ReadFolderSessionMetadata(p string) (map[string]map[string]any, error) {
	entries := map[string]map[string]any{}
	if err := ReadFolderIndex(p, &entries); err != nil {
		return nil, err
	}
	for id, v := range entries {
		if id == "" || v == nil {
			return nil, fmt.Errorf("会话索引条目无效：%s", p)
		}
	}
	return entries, nil
}

// Both documents participate in a cross-file identity constraint.
type indexConflict struct {
	left, right, message string
}

func (e *indexConflict) Error() string { return fmt.Sprintf("%s：%s, %s", e.message, e.left, e.right) }

// Validate the projected library before installing its first file. The source
// is either the verified staging object or the existing device file.
func validateIndexes(library string, files map[string]folderEntry, source func(string) (string, error), profile func() (dp.Profile, error), cache *folderCache) error {
	checked := map[string]string{}
	for p, e := range files {
		if e.Deleted != 0 {
			continue
		}

		switch {
		case p == "data/profile/profile.json":
			profile, err := profile()
			if err != nil {
				return fmt.Errorf("%s: %w", p, err)
			}
			if profile.Kind == "file" {
				image := "data/profile/" + profile.Value
				if asset, ok := files[image]; !ok || asset.Deleted != 0 {
					return &indexConflict{p, image, "资料所引用的头像尚未到达"}
				}
			}
		case p == "data/agent/sessions-meta.json" || strings.Contains(p, "/quizzes/") && strings.HasSuffix(p, ".json"):
			checked[p] = e.Hash
			if cache != nil && e.Hash != "" && cache.Indexes[p] == e.Hash {
				continue
			}
			abs, err := source(p)
			if err != nil {
				return err
			}
			if p == "data/agent/sessions-meta.json" {
				_, err = ReadFolderSessionMetadata(abs)
			} else {
				var doc map[string]json.RawMessage
				err = ReadFolderIndex(abs, &doc)
			}
			if err != nil {
				return fmt.Errorf("%s: %w", p, err)
			}
		}
	}
	if cache != nil {
		cache.Indexes = checked
	}
	return validateGraph(library, files, source, cache)
}

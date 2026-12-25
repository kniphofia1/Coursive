package datasync

import (
	"bufio"
	"bytes"
	"container/heap"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"sort"
	"strings"
)

type recordQueue struct{ sort.StringSlice }

func (q *recordQueue) Push(v any) { q.StringSlice = append(q.StringSlice, v.(string)) }
func (q *recordQueue) Pop() any {
	n := q.Len() - 1
	v := q.StringSlice[n]
	q.StringSlice = q.StringSlice[:n]
	return v
}

// Preserve unrecognized numeric fields exactly and require one entire object.
// A damaged record must leave both original versions available for recovery.
func recordObject(raw json.RawMessage) (map[string]any, bool) {
	var item map[string]any
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.UseNumber()
	if dec.Decode(&item) != nil || item == nil {
		return nil, false
	}
	return item, dec.Decode(new(json.RawMessage)) == io.EOF
}

func quizDefinition(raw json.RawMessage) ([]byte, bool) {
	item, ok := recordObject(raw)
	if !ok {
		return nil, false
	}
	for _, key := range []string{"attempts", "best", "last"} {
		delete(item, key)
	}
	data, err := json.Marshal(item)
	return data, err == nil
}

// An edge preserves the order of two neighbouring records in a replica.
// Stable IDs break ties between independent additions.
func mergeIdentified(groups [][]json.RawMessage) ([]json.RawMessage, bool) {
	rows := map[string]json.RawMessage{}
	next := map[string]map[string]bool{}
	indegree := map[string]int{}
	for _, group := range groups {
		previous := ""
		seen := map[string]bool{}
		for _, raw := range group {
			item, ok := recordObject(raw)
			if !ok {
				return nil, false
			}
			canonical, err := json.Marshal(item)
			if err != nil {
				return nil, false
			}
			id, _ := item["id"].(string)
			if id == "" {
				h := sha256.Sum256(canonical)
				id = "hash:" + hex.EncodeToString(h[:])
			} else {
				id = "id:" + id
			}
			if existing := rows[id]; existing != nil && !bytes.Equal(existing, canonical) {
				return nil, false
			}
			rows[id] = canonical
			if seen[id] {
				continue
			}
			seen[id] = true
			if previous != "" {
				if next[previous] == nil {
					next[previous] = map[string]bool{}
				}
				if !next[previous][id] {
					next[previous][id] = true
					indegree[id]++
				}
			}
			previous = id
		}
	}
	ready := &recordQueue{}
	for id := range rows {
		if indegree[id] == 0 {
			heap.Push(ready, id)
		}
	}
	merged := make([]json.RawMessage, 0, len(rows))
	for ready.Len() > 0 {
		id := heap.Pop(ready).(string)
		merged = append(merged, rows[id])
		for child := range next[id] {
			indegree[child]--
			if indegree[child] == 0 {
				heap.Push(ready, child)
			}
		}
	}
	return merged, len(merged) == len(rows)
}
func (s *Service) mergeFolderRecords(ctx context.Context, f *folderStorage, entries map[string]folderEntry, unavailable map[string]error) error {
paths:
	for p, v := range entries {
		metadata := p == "data/agent/sessions-meta.json"
		if v.Deleted != 0 || len(v.Frontier) < 2 || (!metadata && !strings.HasSuffix(p, ".jsonl") && !strings.Contains(p, "/quizzes/")) {
			continue
		}
		var versions []Entry
		seen := map[string]bool{}
		for _, op := range v.Frontier {
			if op.Deleted == 0 && !seen[op.Hash] {
				versions = append(versions, op.Entry)
				seen[op.Hash] = true
			}
		}
		if len(versions) < 2 {
			continue
		}
		// Stable version order gives append-only record unions deterministic bytes.
		// Metadata retains the selected version's fields for an existing session.
		if !metadata {
			sort.Slice(versions, func(i, j int) bool { return versions[i].Hash < versions[j].Hash })
		}
		// Bound the whole merge, not just each version: alternatives are remote input.
		var mergeBytes int64
		for _, entry := range versions {
			if entry.Size < 0 || entry.Size > folderRecordLimit-mergeBytes {
				mergeBytes = folderRecordLimit + 1
				break
			}
			mergeBytes += entry.Size
		}
		if mergeBytes > folderRecordLimit {
			return fmt.Errorf("并发记录超过合并大小限制：%s", p)
		}
		contents := [][]byte{}
		for _, entry := range versions {
			var buf bytes.Buffer
			r, err := f.open(ctx, "objects/"+entry.Hash)
			if err == nil {
				err = copyVerified(ctx, &buf, r, entry.Size, entry.Hash)
				r.Close()
			}
			if err != nil {
				unavailable[p] = fmt.Errorf("%s (%s): %w", p, hashPrefix(entry.Hash), err)
				continue paths
			}
			b := buf.Bytes()
			contents = append(contents, b)
		}
		if len(contents) == 0 {
			continue
		}
		var b []byte
		if metadata {
			var err error
			b, err = mergeFolderSessionMetadata(contents, "")
			if err != nil {
				return fmt.Errorf("%s：%w", p, err)
			}
		} else {
			groups := [][]json.RawMessage{}
			var quiz map[string]json.RawMessage
			var definition []byte
			valid := true
			for _, b := range contents {
				if strings.Contains(p, "/quizzes/") {
					var doc map[string]json.RawMessage
					if json.Unmarshal(b, &doc) != nil {
						valid = false
						break
					}
					candidate, ok := quizDefinition(doc["quiz"])
					if !ok || quiz != nil && !bytes.Equal(definition, candidate) {
						valid = false
						break
					}
					if quiz == nil {
						quiz, definition = doc, candidate
					}
					var attempts []json.RawMessage
					if json.Unmarshal(doc["attempts"], &attempts) != nil {
						valid = false
						break
					}
					groups = append(groups, attempts)
				} else {
					var records []json.RawMessage
					scan := bufio.NewScanner(bytes.NewReader(b))
					scan.Buffer(make([]byte, 4096), 4<<20)
					for scan.Scan() {
						if len(bytes.TrimSpace(scan.Bytes())) > 0 {
							records = append(records, append([]byte{}, scan.Bytes()...))
						}
					}
					if scan.Err() != nil {
						valid = false
						break
					}
					groups = append(groups, records)
				}
			}
			if !valid {
				continue
			}
			merged, ok := mergeIdentified(groups)
			if !ok {
				continue
			}
			if quiz != nil {
				attempts, err := json.Marshal(merged)
				if err != nil {
					return err
				}
				quiz["attempts"] = attempts
				b, err = json.Marshal(quiz)
				if err != nil {
					return err
				}
			} else {
				for _, row := range merged {
					b = append(b, row...)
					b = append(b, '\n')
				}
			}
		}
		sum := sha256.Sum256(b)
		hash := hex.EncodeToString(sum[:])
		if e := f.put(ctx, "objects/"+hash, bytes.NewReader(b)); e != nil {
			return e
		}
		v.Hash = hash
		v.Size = int64(len(b))
		entries[p] = v
	}
	return nil
}

// A concurrent new session must not disappear when another device publishes
// a different course index. Existing IDs keep the selected version's fields.
func mergeFolderSessionMetadata(contents [][]byte, course string) ([]byte, error) {
	merged := map[string]json.RawMessage{}
	for _, content := range contents {
		var records map[string]json.RawMessage
		if json.Unmarshal(content, &records) != nil || records == nil {
			return nil, fmt.Errorf("会话索引无效")
		}
		for id, raw := range records {
			var owner struct {
				CourseID string `json:"course_id"`
			}
			if id == "" || bytes.Equal(bytes.TrimSpace(raw), []byte("null")) || json.Unmarshal(raw, &owner) != nil || (course != "" && owner.CourseID != course) {
				return nil, fmt.Errorf("会话索引归属无效")
			}
			if _, exists := merged[id]; !exists {
				merged[id] = raw
			}
		}
	}
	return json.Marshal(merged)
}

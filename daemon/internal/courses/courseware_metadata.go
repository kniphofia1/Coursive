package courses

import (
	"bytes"
	"encoding/json"
	"slices"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/canvasfiles"
)

// CoursewareInfo is a read view. Mutations retain fields owned by other writers.
func readCoursewareMetadata(raw json.RawMessage) (map[string]json.RawMessage, error) {
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(raw, &fields); err != nil || fields == nil {
		return nil, canvas.ErrStudyInvalid
	}
	return fields, nil
}

func coursewareMetadataWithFormerPath(raw json.RawMessage, previous, active string) (map[string]json.RawMessage, int, error) {
	fields, err := readCoursewareMetadata(raw)
	if err != nil {
		return nil, 0, err
	}
	var paths []string
	if value, exists := fields["previous_paths"]; exists {
		if err := json.Unmarshal(value, &paths); err != nil {
			return nil, 0, canvas.ErrStudyInvalid
		}
	}
	paths = slices.DeleteFunc(paths, func(p string) bool { return p == active || p == previous })
	paths = append(paths, previous)
	fields["previous_paths"], _ = json.Marshal(paths)
	return fields, len(paths), nil
}

func relocateCoursewareMetadata(raw json.RawMessage, from, to, name string, movedParseTree bool) (json.RawMessage, error) {
	fields, count, err := coursewareMetadataWithFormerPath(raw, from, to)
	if err != nil {
		return nil, err
	}
	if count > 64 {
		return nil, fileProblem("该课件已保留 64 条旧路径，请从资料页处理")
	}
	fields["name"], _ = json.Marshal(name)

	var parse map[string]json.RawMessage
	if value, exists := fields["parse"]; exists {
		if err := json.Unmarshal(value, &parse); err != nil {
			return nil, canvas.ErrStudyInvalid
		}
	}
	if value, exists := parse["md"]; exists {
		var md string
		if err := json.Unmarshal(value, &md); err != nil {
			return nil, canvas.ErrStudyInvalid
		}
		if md != "" {
			suffix, ok := strings.CutPrefix(md, canvas.ParsedDir(from)+"/")
			if !ok || !movedParseTree || !canvasfiles.PortablePath(md) {
				return nil, fileProblem("课件解析目录不完整")
			}
			parse["md"], _ = json.Marshal(canvas.ParsedDir(to) + "/" + suffix)
			fields["parse"], err = json.Marshal(parse)
			if err != nil {
				return nil, err
			}
		}
	}
	return json.Marshal(fields)
}

// The manifest indents embedded JSON and the receipt compacts it. Compare the
// full record, including unknown fields, after applying the receipt's encoding.
func sameCoursewareMetadata(current, expected json.RawMessage) bool {
	if bytes.Equal(current, expected) {
		return true
	}
	a, errA := json.Marshal(current)
	b, errB := json.Marshal(expected)
	return errA == nil && errB == nil && bytes.Equal(a, b)
}

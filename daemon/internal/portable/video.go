package portable

import (
	"path"
	"slices"
	"strings"
)

func IsVideoFile(rel string) bool {
	return slices.Contains([]string{".mp4", ".mov", ".m4v", ".mkv", ".webm", ".avi", ".ts"}, strings.ToLower(path.Ext(rel)))
}

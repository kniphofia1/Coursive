package canvas

import (
	"path"
	"strings"
)

func IsNotePath(rel string) bool {
	dir := path.Dir(rel)
	return path.Clean(rel) == rel && !strings.Contains(rel, "\\") && strings.HasSuffix(rel, ".md") &&
		strings.HasPrefix(dir, "spaces/") && strings.Contains(dir, "/materials/notes") && (strings.HasSuffix(dir, "/materials/notes") || strings.Contains(dir, "/materials/notes/"))
}

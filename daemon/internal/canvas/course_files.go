package canvas

import (
	"context"
	"crypto/sha256"
	"fmt"
	"io"
	"os"
	"path"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func FileChanged(rel string) error {
	return fmt.Errorf("%w：资料已变化，请重新读取后再试（%s）", ErrStudyConflict, rel)
}

func CourseFileOpen(root *os.Root, rel string) (*os.File, error) {
	if err := CheckedStudyDir(root, path.Dir(rel), false); err != nil {
		return nil, err
	}
	return OpenRootedRegularFile(root, rel)
}

type CourseFileReader struct {
	Ctx  context.Context
	File *os.File
}

func (r CourseFileReader) Read(p []byte) (int, error) {
	if err := r.Ctx.Err(); err != nil {
		return 0, err
	}
	return r.File.Read(p)
}

func HasCleanCoursePath(course store.Course, rel string) bool {
	if course.Dir == "" || path.Clean(rel) != rel || strings.Contains(rel, "\\") || !strings.HasPrefix(rel, course.Dir+"/") {
		return false
	}
	for _, part := range strings.Split(rel, "/") {
		if strings.HasPrefix(part, ".") {
			return false
		}
	}
	return true
}

func CourseFileVersion(ctx context.Context, root *os.Root, rel string) (string, int64, error) {
	f, err := CourseFileOpen(root, rel)
	if err != nil {
		return "", 0, err
	}
	defer f.Close()
	return HashCourseFile(ctx, f)
}

func HashCourseFile(ctx context.Context, f *os.File) (string, int64, error) {
	h := sha256.New()
	n, err := io.Copy(h, CourseFileReader{Ctx: ctx, File: f})
	if err == nil {
		err = ctx.Err()
	}
	if err != nil {
		return "", n, err
	}
	return fmt.Sprintf("%x", h.Sum(nil)), n, nil
}

func LookupCourseFile(items []CatalogItem, rel string) (CatalogItem, bool) {
	for _, item := range items {
		if item.Path == rel {
			return item, true
		}
	}
	return CatalogItem{}, false
}

package canvas

import (
	"context"
	"sync"

	"github.com/walkerkiller/coursive/daemon/internal/media"
	"github.com/walkerkiller/coursive/daemon/internal/pluginfabric"
	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/store"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

// CourseQueries supplies only the lookups needed for a board. The owning
// course service also resolves external lecture identities before editing.
type CourseQueries interface {
	Courseware(context.Context, string) ([]store.Asset, error)
	CoursewareAt(context.Context, string, string) (store.Asset, error)
	CurrentCoursewarePath(context.Context, string) string
	EnsureCourse(context.Context, string) (string, error)
	EnsureLecture(context.Context, string) (store.Course, store.Lecture, string, error)
}

type Service struct {
	transfers       transferHistory
	Root            string
	Store           *store.Store
	Native          *spaces.Catalog
	courses         CourseQueries
	PublishInk      func(string, []pluginfabric.InkSummary)
	Media           media.MediaProvider
	PDF             PDFProvider
	Entities        vault.Entities
	Commits         vault.Commits
	attachmentPaths sync.Map
	materialParses  sync.Map
	Keys            materialKeyCache
	cardCache       map[string]canvasCards
}

func NewService(root string, st *store.Store, native *spaces.Catalog, courses CourseQueries) *Service {
	return &Service{Root: root, Store: st, Native: native, courses: courses}
}

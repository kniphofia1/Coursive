package library

import (
	"github.com/walkerkiller/coursive/daemon/internal/courses"
	"github.com/walkerkiller/coursive/daemon/internal/export"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

// Library assembles one generation of the domain services.
type Library struct{ *Exports }

type Exports = export.Service

func Open(root string, st *store.Store) (*Library, error) {
	c, err := courses.Open(root, st)
	if err != nil {
		return nil, err
	}
	return &Library{Exports: &export.Service{Courses: c}}, nil
}

package export

import (
	"sync"

	"github.com/walkerkiller/coursive/daemon/internal/courses"
)

type Courses = courses.Service

type Service struct {
	*Courses
	exportMu sync.Mutex
}

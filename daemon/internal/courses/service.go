package courses

import (
	"sync/atomic"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
)

type Boards = canvas.Service

type Service struct {
	*Boards
	tpl                  atomic.Pointer[Templates]
	pendingCourseBatches map[string]courseFileReceipt
	artifactDownloads    map[string]struct{}
}

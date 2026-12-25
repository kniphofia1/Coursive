//go:build !darwin && !linux && !windows

package canvas

import "os"

func materialChangeTime(*os.File) (int64, bool) { return 0, false }

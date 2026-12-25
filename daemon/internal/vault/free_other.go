//go:build !darwin && !linux && !windows

package vault

import "os"

func Available(*os.Root) (uint64, error) { return 0, os.ErrInvalid }

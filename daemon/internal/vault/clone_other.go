//go:build !darwin

package vault

import "os"

func cloneMedia(*os.File, *os.Root, string) (bool, error) { return false, nil }
func CanClone(*os.Root, *os.Root) bool                    { return false }

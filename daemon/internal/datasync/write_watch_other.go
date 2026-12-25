//go:build !linux

package datasync

// These platforms use the change stamp and file identity recheck.
func watchWrites([]installation) (func() bool, func(), error) {
	return func() bool { return false }, func() {}, nil
}

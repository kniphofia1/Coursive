package export

import (
	"bytes"
	"context"
	"io"
	"sort"

	"github.com/walkerkiller/coursive/daemon/internal/canvasbundle"
)

func WriteBundle(ctx context.Context, w io.Writer, title, mode string, metadata map[string][]byte, files map[string]func() (io.ReadCloser, error)) (string, error) {
	var err error
	bundle := canvasbundle.NewWriter(w, title, mode)
	names := make([]string, 0, len(metadata)+len(files))
	for name := range metadata {
		names = append(names, name)
	}
	for name := range files {
		if _, ok := metadata[name]; !ok {
			names = append(names, name)
		}
	}
	sort.Strings(names)
	for _, name := range names {
		if err := ctx.Err(); err != nil {
			return "", err
		}
		if data, ok := metadata[name]; ok {
			if err = bundle.Add(name, bytes.NewReader(data)); err != nil {
				return "", err
			}
			continue
		}
		f, err := files[name]()
		if err != nil {
			return "", err
		}
		err = bundle.Add(name, f)
		f.Close()
		if err != nil {
			return "", err
		}
	}
	return title, bundle.Finish()
}

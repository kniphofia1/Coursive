package canvas

import (
	"context"
	"encoding/json"
	"io"
	"os"
	"path"
	"sync"

	"github.com/walkerkiller/coursive/daemon/internal/mineru"
)

type materialStamp struct {
	info      os.FileInfo
	change    int64
	cacheable bool
}

func statMaterial(f *os.File) (materialStamp, error) {
	info, err := f.Stat()
	if err != nil {
		return materialStamp{}, err
	}
	change, ok := materialChangeTime(f)
	return materialStamp{info, change, ok}, nil
}

func (s materialStamp) same(other materialStamp) bool {
	return s.cacheable == other.cacheable && s.change == other.change && os.SameFile(s.info, other.info) &&
		s.info.Size() == other.info.Size() && s.info.ModTime().Equal(other.info.ModTime())
}

type materialKeyCache struct {
	sync.Mutex
	Values map[string]materialKeyEntry
}

type materialKeyEntry struct {
	stamp materialStamp
	key   string
}

func materialRecipeKey(f *os.File, label string, settings mineru.Status) string {
	options, _ := json.Marshal(settings.Options)
	return f.Name() + "\x00" + settings.Mode + "\x00" + path.Ext(label) + "\x00" + string(options)
}

func (l *Service) rememberMaterialKey(f *os.File, label string, settings mineru.Status, stamp materialStamp, key string) {
	if !stamp.cacheable {
		return
	}
	name := materialRecipeKey(f, label, settings)
	l.Keys.Lock()
	defer l.Keys.Unlock()
	if l.Keys.Values == nil {
		l.Keys.Values = make(map[string]materialKeyEntry)
	}
	if _, ok := l.Keys.Values[name]; !ok && len(l.Keys.Values) >= 64 {
		for old := range l.Keys.Values {
			delete(l.Keys.Values, old)
			break
		}
	}
	l.Keys.Values[name] = materialKeyEntry{stamp, key}
}

func (l *Service) passageParseKey(ctx context.Context, f *os.File, label string, settings mineru.Status, stamp materialStamp) (string, error) {
	if err := ctx.Err(); err != nil {
		return "", err
	}
	name := materialRecipeKey(f, label, settings)
	l.Keys.Lock()
	hit, ok := l.Keys.Values[name]
	l.Keys.Unlock()
	if ok && stamp.cacheable && stamp.same(hit.stamp) {
		return hit.key, nil
	}
	key, err := materialParseKey(ctx, io.NewSectionReader(f, 0, stamp.info.Size()), label, settings)
	if err != nil {
		return "", err
	}
	after, err := statMaterial(f)
	if err != nil {
		return "", err
	}
	if !stamp.same(after) {
		return "", ErrStudyConflict
	}
	l.rememberMaterialKey(f, label, settings, after, key)
	return key, nil
}

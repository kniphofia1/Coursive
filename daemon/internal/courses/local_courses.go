package courses

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/store"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

var ErrLocalInvalid = errors.New("本地课程输入无效")

func localID() (string, error) {
	b := make([]byte, 12)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return "local-" + hex.EncodeToString(b), nil
}

func (l *Service) CreateLocalCourse(ctx context.Context, title, teacher string) (store.Course, error) {
	title, teacher = strings.TrimSpace(title), strings.TrimSpace(teacher)
	if title == "" || utf8.RuneCountInString(title) > 200 || utf8.RuneCountInString(teacher) > 100 {
		return store.Course{}, fmt.Errorf("%w：请填写 1–200 字的课程名称", ErrLocalInvalid)
	}
	id, err := localID()
	if err != nil {
		return store.Course{}, err
	}
	return l.createLocalCourse(ctx, id, title, teacher, "local", "")
}

func (l *Service) CreateDeskCourse(ctx context.Context, operation, title, term, description string) (store.Course, error) {
	if strings.TrimSpace(title) == "" || utf8.RuneCountInString(title) > 200 || len(term) > 256 || len(description) > 8000 {
		return store.Course{}, canvas.ErrStudyInvalid
	}
	if term == "" {
		term = "local"
	}
	return l.createLocalCourse(ctx, "local-"+vault.MaterialHash([]byte(operation))[:24], strings.TrimSpace(title), "", term, description)
}

func (l *Service) createLocalCourse(ctx context.Context, id, title, teacher, term, description string) (store.Course, error) {
	l.Commits.Lock()
	defer l.Commits.Unlock()
	c := store.Course{ID: id, Title: title, Teacher: teacher, Term: term, Description: description, Teachers: json.RawMessage("[]")}
	space, err := l.courseSpace(ctx, c)
	if err != nil {
		return c, err
	}
	c.Dir = space.Dir()
	var saved courseMeta
	if json.Unmarshal(space.Course, &saved) != nil || saved.ID != id || saved.Description != description || saved.Title != title || saved.Term != term {
		return c, canvas.ErrStudyConflict
	}
	if err := l.Store.AdoptCourse(ctx, c); err != nil {
		return c, err
	}
	return l.Store.Course(ctx, id)
}

// ImportLocalVideo publishes one complete lesson. Failed uploads leave no
// manifest or index row; published manifests can rebuild the index after a crash.
func (l *Service) ImportLocalVideo(ctx context.Context, courseID, name string, input io.Reader) (store.Lecture, error) {
	if !store.IsLocalCourse(courseID) {
		return store.Lecture{}, fmt.Errorf("%w：只能向本地课程添加视频", ErrLocalInvalid)
	}
	if name == "" || filepath.Base(name) != name || strings.ContainsAny(name, "\\\x00") {
		return store.Lecture{}, fmt.Errorf("%w：视频文件名无效", ErrLocalInvalid)
	}
	ext := strings.ToLower(filepath.Ext(name))
	if !map[string]bool{".mp4": true, ".mov": true, ".m4v": true, ".mkv": true, ".webm": true}[ext] {
		return store.Lecture{}, fmt.Errorf("%w：支持 MP4、MOV、M4V、MKV、WebM 视频", ErrLocalInvalid)
	}
	if err := ctx.Err(); err != nil {
		return store.Lecture{}, err
	}
	c, err := l.Store.Course(ctx, courseID)
	if err != nil {
		return store.Lecture{}, err
	}
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return store.Lecture{}, err
	}
	defer root.Close()
	// Refuse redirected course directories, including symlinked ancestors.
	parts := strings.Split(filepath.ToSlash(c.Dir), "/")
	if len(parts) != 2 || parts[0] != "spaces" || parts[1] == "" || parts[1] == ".." {
		return store.Lecture{}, fmt.Errorf("%w：课程目录无效", ErrLocalInvalid)
	}
	for i := range parts {
		fi, err := root.Lstat(strings.Join(parts[:i+1], "/"))
		if err != nil {
			return store.Lecture{}, err
		}
		if !fi.IsDir() || fi.Mode()&os.ModeSymlink != 0 {
			return store.Lecture{}, fmt.Errorf("%w：课程目录不可为符号链接", ErrLocalInvalid)
		}
	}
	id, err := localID()
	if err != nil {
		return store.Lecture{}, err
	}
	// Monotonic timestamps in identities preserve import order without class dates.
	id = fmt.Sprintf("local-%019d-%s", time.Now().UnixNano(), strings.TrimPrefix(id, "local-"))
	tmp := ".local-upload-" + id
	if err := vault.At(root).Mkdir(tmp, 0700); err != nil {
		return store.Lecture{}, err
	}
	defer vault.At(root).RemoveAll(tmp)
	f, err := vault.At(root).OpenFile(tmp+"/video"+ext, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0644)
	if err != nil {
		return store.Lecture{}, err
	}
	digest := sha256.New()
	n, copyErr := io.Copy(io.MultiWriter(f, digest), io.LimitReader(canvas.LocalUploadReader{Ctx: ctx, Input: input}, canvas.LocalVideoLimit+1))
	checksum := hex.EncodeToString(digest.Sum(nil))
	var existing store.Lecture
	checked := make(map[string]videoCheck)
	if copyErr == nil && n > 0 && n <= canvas.LocalVideoLimit && ctx.Err() == nil {
		// A lost response need not cause a second probe or sync of disposable
		// bytes. New media is still synced and closed before any publication.
		l.Commits.Lock()
		existing, copyErr = l.importedVideo(ctx, root, courseID, name, checksum, n, checked)
		l.Commits.Unlock()
		if copyErr == nil && existing.ID == "" {
			copyErr = f.Sync()
		}
	}
	closeErr := f.Close()
	if copyErr != nil {
		return store.Lecture{}, copyErr
	}
	if closeErr != nil {
		return store.Lecture{}, closeErr
	}
	if n > canvas.LocalVideoLimit {
		return store.Lecture{}, canvas.ErrLocalLimit
	}
	if err := ctx.Err(); err != nil {
		return store.Lecture{}, err
	}
	if n == 0 {
		return store.Lecture{}, fmt.Errorf("%w：视频文件为空", ErrLocalInvalid)
	}
	if existing.ID != "" {
		return existing, nil
	}
	duration, err := l.videoDuration(ctx, l.Abs(tmp+"/video"+ext))
	if err != nil {
		return store.Lecture{}, err
	}
	title := strings.TrimSpace(strings.TrimSuffix(name, filepath.Ext(name)))
	if title == "" {
		title = "视频"
	}
	lec := store.Lecture{ID: id, CourseID: c.ID, Title: title, Lecturer: c.Teacher, HasPlayback: true, DurationS: duration}
	g := l.Native.Snapshot()
	owner, ok := g.Course(c.ID)
	if !ok {
		return store.Lecture{}, canvas.ErrStudyInvalid
	}
	board := g.Format.NewCanvas(owner, spaces.Key(g.Format.LibraryID, "lecture-canvas", id), lec.Title)
	board.Created = time.Now().Unix()
	board.Updated = board.Created
	lec.Dir = board.SourceDir(owner)

	meta, _ := json.Marshal(map[string]any{"name": name, "uploaded": true, "sha256": checksum})
	a := store.Asset{LectureID: id, Kind: "video", Path: lec.Dir + "/video" + ext, Bytes: n, Meta: meta}
	manifest := newLectureManifest(c, lec, []store.Asset{a})
	manifest.Source = "local"
	if err := vault.WriteJSON(l.Abs(tmp+"/lecture.json"), manifest); err != nil {
		return store.Lecture{}, err
	}
	l.Commits.Lock()
	defer l.Commits.Unlock()
	// Another upload may have won during media probing.
	if existing, err := l.importedVideo(ctx, root, courseID, name, checksum, n, checked); err != nil || existing.ID != "" {
		return existing, err
	}
	if err := ctx.Err(); err != nil {
		return store.Lecture{}, err
	}
	if err := vault.At(root).Rename(tmp, lec.Dir); err != nil {
		return store.Lecture{}, err
	}
	if err := l.Native.PublishCanvas(root, board, ""); err != nil {
		return lec, errors.Join(err, vault.At(root).Rename(lec.Dir, tmp))
	}
	raw, err := json.Marshal(manifest)
	if err != nil {
		return lec, err
	}
	err = l.Native.UpdateSpace(root, owner.ID, func(s *spaces.Space) error {
		s.Sources = append(s.Sources, spaces.Source{CourseID: c.ID, LectureID: id, CanvasID: board.ID, Metadata: raw})
		rel := strings.TrimPrefix(a.Path, s.Dir()+"/")
		s.Materials = append(s.Materials, spaces.Material{ID: spaces.Key(g.Format.LibraryID, "material", s.ID+"/"+rel), SpaceID: s.ID, Path: rel, Size: n, Hash: checksum})
		return nil
	})
	if err != nil {
		return lec, err
	}
	if err := l.Store.AdoptLecture(ctx, lec); err != nil {
		return lec, err
	}
	if err := l.Store.PutAsset(ctx, a); err != nil {
		return lec, err
	}
	return l.Store.Lecture(ctx, id)
}

// A manifest is an index, not proof of the bytes still on disk. Keep checks
// local to this upload so a later import cannot reuse a stale verification.
type videoCheck struct {
	info    os.FileInfo
	matches bool
}

func checkVideo(ctx context.Context, root *os.Root, path, checksum string, size int64) (videoCheck, error) {
	f, err := vault.OpenFile(root, path)
	if err != nil {
		return videoCheck{}, err
	}
	info, err := f.Stat()
	if err != nil {
		return videoCheck{}, errors.Join(err, f.Close())
	}
	digest := sha256.New()
	n, readErr := io.Copy(digest, io.LimitReader(canvas.LocalUploadReader{Ctx: ctx, Input: f}, size+1))
	if err := errors.Join(readErr, f.Close()); err != nil {
		return videoCheck{}, err
	}
	return videoCheck{info: info, matches: n == size && hex.EncodeToString(digest.Sum(nil)) == checksum}, nil
}

// Enter and return with Commits held. Drop it for the bulk read, then look
// again under the lock in case another importer published or removed a lesson.
func (l *Service) importedVideo(ctx context.Context, root *os.Root, courseID, name, checksum string, size int64, checked map[string]videoCheck) (store.Lecture, error) {
retry:
	for {
		videos, err := l.Store.CourseVideos(ctx, courseID)
		if err != nil {
			return store.Lecture{}, err
		}
		for _, asset := range videos {
			var m struct {
				Name   string `json:"name"`
				SHA256 string `json:"sha256"`
			}
			if json.Unmarshal(asset.Meta, &m) != nil || m.Name != name || m.SHA256 != checksum {
				continue
			}
			fi, err := root.Lstat(asset.Path)
			if errors.Is(err, os.ErrNotExist) {
				continue
			}
			if err != nil {
				return store.Lecture{}, err
			}
			if !fi.Mode().IsRegular() || fi.Size() != size {
				continue
			}
			check, ok := checked[asset.Path]
			if !ok {
				l.Commits.Unlock()
				check, err = checkVideo(ctx, root, asset.Path, checksum, size)
				l.Commits.Lock()
				if err != nil {
					return store.Lecture{}, err
				}
				checked[asset.Path] = check
				continue retry
			}
			if !os.SameFile(check.info, fi) || check.info.Size() != fi.Size() || !check.info.ModTime().Equal(fi.ModTime()) {
				return store.Lecture{}, canvas.ErrStudyConflict
			}
			if check.matches {
				return l.Store.Lecture(ctx, asset.LectureID)
			}
		}
		return store.Lecture{}, nil
	}
}

func (l *Service) videoDuration(ctx context.Context, filename string) (int64, error) {
	if l.Media == nil {
		return localVideoDuration(ctx, filename)
	}
	seconds, err := l.Media.Duration(ctx, filename, true)
	if err != nil {
		return 0, err
	}
	if seconds <= 0 || seconds > 365*86400 || math.IsNaN(seconds) {
		return 0, ErrLocalInvalid
	}
	return int64(math.Ceil(seconds)), nil
}

func localVideoDuration(ctx context.Context, filename string) (int64, error) {
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, "ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries", "stream=codec_type:format=duration", "-of", "json", filename)
	var out localProbeOutput
	cmd.Stdout = &out
	if err := cmd.Run(); err != nil {
		if errors.Is(err, exec.ErrNotFound) {
			return 0, errors.New("无法导入视频：未找到 ffprobe，请打开首页「功能准备」或设置 → 诊断安装 FFmpeg（包含 ffprobe）")
		}
		return 0, fmt.Errorf("%w：无法读取视频，请确认文件可播放", ErrLocalInvalid)
	}
	var info struct {
		Streams []struct {
			Type string `json:"codec_type"`
		} `json:"streams"`
		Format struct {
			Duration string `json:"duration"`
		} `json:"format"`
	}
	if json.Unmarshal(out, &info) != nil || len(info.Streams) == 0 {
		return 0, fmt.Errorf("%w：文件没有视频轨道", ErrLocalInvalid)
	}
	duration, err := strconv.ParseFloat(info.Format.Duration, 64)
	if err != nil || math.IsNaN(duration) || math.IsInf(duration, 0) || duration <= 0 || duration > 365*86400 {
		return 0, fmt.Errorf("%w：视频时长无效", ErrLocalInvalid)
	}
	return int64(math.Ceil(duration)), nil
}

type localProbeOutput []byte

func (b *localProbeOutput) Write(p []byte) (int, error) {
	if len(*b)+len(p) > 16384 {
		return 0, errors.New("video metadata exceeds limit")
	}
	*b = append(*b, p...)
	return len(p), nil
}

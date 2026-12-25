package export

import (
	"context"
	"errors"
	"fmt"
	"maps"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/courses"
	"github.com/walkerkiller/coursive/daemon/internal/store"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

// ExportSkill mirrors lectures into the course-notes workspace layout.
// Same-volume originals can be hard-linked without making a second copy.
func (l *Service) ExportSkill(ctx context.Context, root string) (int, error) {
	l.exportMu.Lock()
	defer l.exportMu.Unlock()
	courses, err := l.Store.Courses(ctx)
	if err != nil {
		return 0, err
	}
	source, err := os.OpenRoot(l.Root)
	if err != nil {
		return 0, err
	}
	defer source.Close()
	var target *os.Root
	n := 0
	for _, course := range courses {
		lectures, err := l.Store.Lectures(ctx, course.ID)
		if err != nil {
			return n, err
		}
		for _, lec := range lectures {
			if lec.Dir == "" || lec.Segments == 0 {
				continue
			}
			if target == nil {
				target, err = vault.CreateRoot(root, 0755)
				if err != nil {
					return n, err
				}
				defer target.Close()
			}
			if err := l.exportSkillLecture(ctx, source, target, course, lec); err != nil {
				return n, fmt.Errorf("导出课次 %q: %w", lec.Title, err)
			}
			n++
		}
	}
	return n, nil
}

func (l *Service) exportSkillLecture(ctx context.Context, source, target *os.Root, course store.Course, lec store.Lecture) error {
	rel := path.Join("raw", canvas.Sanitize(course.Title, "课程"), l.LectureDirName(lec), "原始数据")
	raw, err := OpenPath(target, rel)
	if err != nil {
		return err
	}
	defer raw.Close()
	tdir, err := OpenPath(raw, "transcript")
	if err != nil {
		return err
	}
	defer tdir.Close()
	sdir, err := OpenPath(raw, "slides")
	if err != nil {
		return err
	}
	defer sdir.Close()

	rawPath := filepath.Join(target.Name(), filepath.FromSlash(rel))
	transcriptPath, slidesPath := filepath.Join(rawPath, "transcript"), filepath.Join(rawPath, "slides")
	base := course.ID + "_" + lec.ID
	subtitle := base + ".srt"
	if err := exportSkillFile(ctx, source, tdir, path.Join(lec.Dir, courses.TranscriptSRT), subtitle); err != nil {
		return err
	}
	segments, err := l.Store.Segments(ctx, lec.ID, 0, 0)
	if err != nil {
		return err
	}
	var txt strings.Builder
	for _, segment := range segments {
		txt.WriteString(segment.Text + " ")
	}
	transcript := base + ".txt"
	if err := filecommit.Replace(tdir, transcript, strings.NewReader(strings.TrimSpace(txt.String())+"\n"), 0o644); err != nil {
		return err
	}

	slides, err := l.Store.Slides(ctx, lec.ID)
	if err != nil {
		return err
	}
	var items []map[string]any
	for _, slide := range slides {
		if slide.Path == "" {
			continue
		}
		name := path.Base(slide.Path)
		dst := filepath.Join(slidesPath, name)
		if err := exportSkillFile(ctx, source, sdir, slide.Path, name); err != nil {
			return err
		}
		items = append(items, map[string]any{"created_sec": slide.TSec, "image_url": slide.RemoteURL, "filename": name, "filepath": dst})
	}
	const slideIndex = "index.json"
	if err := vault.WriteRootedJSON(sdir, slideIndex, map[string]any{"course_id": course.ID, "sub_id": lec.ID, "items": items}); err != nil {
		return err
	}

	artifacts := map[string]string{
		"transcript_txt": filepath.Join(transcriptPath, transcript), "subtitle_srt": filepath.Join(transcriptPath, subtitle),
		"slides_dir": slidesPath, "slide_index": filepath.Join(slidesPath, slideIndex),
	}
	timeline := path.Join(lec.Dir, "timeline.txt")
	if _, err := source.Lstat(timeline); err == nil {
		dst := base + "_timeline.txt"
		if err := exportSkillFile(ctx, source, raw, timeline, dst); err != nil {
			return err
		}
		artifacts["timeline_txt"] = filepath.Join(rawPath, dst)
	} else if !errors.Is(err, os.ErrNotExist) {
		return err
	}
	assets, err := l.Courseware(ctx, lec.ID)
	if err != nil {
		return err
	}
	if err := exportSkillCourseware(ctx, source, raw, course.ID, lec.ID, assets); err != nil {
		return err
	}
	if len(assets) > 0 {
		artifacts["materials_dir"] = filepath.Join(rawPath, "materials")
	}
	return vault.WriteRootedJSON(raw, "manifest.json", map[string]any{
		"course_id": course.ID, "sub_id": lec.ID, "course_title": course.Title, "session_title": lec.Title,
		"agent": "coursive", "agents": []string{"coursive"}, "base_name": base,
		"generated_at": time.Now().Format(time.RFC3339), "duration_seconds": lec.DurationS,
		"artifacts": artifacts,
	})
}

// Publish only after the streamed copy is complete. A failed refresh
// leaves the last export at its address.
func exportSkillFile(ctx context.Context, source, dest *os.Root, from, name string) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	in, err := canvas.CourseFileOpen(source, from)
	if err != nil {
		return err
	}
	defer in.Close()
	if current, err := dest.Lstat(name); err == nil {
		if !current.Mode().IsRegular() {
			return fmt.Errorf("%w: 导出路径已被占用 %q", canvas.ErrStudyConflict, name)
		}
	} else if !errors.Is(err, os.ErrNotExist) {
		return err
	}
	return filecommit.Replace(dest, name, canvas.CourseFileReader{Ctx: ctx, File: in}, 0o644)
}

func exportSkillCourseware(ctx context.Context, source, raw *os.Root, course, lecture string, assets []store.Asset) error {
	ownership, err := ReadSkillMarkdownOwnership(ctx, raw, course, lecture)
	if err != nil || len(assets) == 0 && len(ownership.Files) == 0 {
		return err
	}
	dir, err := OpenPath(raw, "materials")
	if err != nil {
		return err
	}
	defer dir.Close()
	active := make(map[string]bool)
	for _, a := range assets {
		name := path.Base(a.Path)
		markdown := name + ".md"
		current, err := exportSkillMarkdown(ctx, source, raw, dir, &ownership, a, markdown)
		if err != nil {
			return err
		}
		if current {
			active[strings.ToLower(markdown)] = true
		}
		if err := exportSkillFile(ctx, source, dir, a.Path, name); err != nil {
			return err
		}
	}
	removed := false
	for _, name := range slices.Sorted(maps.Keys(ownership.Files)) {
		// A case-only filename change may still address the same file.
		if active[strings.ToLower(name)] {
			continue
		}
		if err := removeOwnedSkillMarkdown(ctx, dir, name, ownership.Files[name]); err != nil {
			return err
		}
		delete(ownership.Files, name)
		removed = true
	}
	if removed {
		return vault.WriteRootedJSON(raw, SkillMarkdownOwnershipFile, ownership)
	}
	return nil
}

package store

import (
	"context"
	"database/sql"
)

type CourseAssetChange struct {
	Before *Asset
	After  *Asset
}

type CourseNoteChange struct {
	ID, Path, Before, After string
}

func (s *Store) CommitVideoDownload(ctx context.Context, token string, asset Asset, durationS int64, thumb string, write func() error) error {
	return s.mirrorFiles(ctx, token, func(tx *sql.Tx) error {
		if err := putAsset(ctx, tx, asset); err != nil {
			return err
		}
		return setLectureMedia(ctx, tx, asset.LectureID, durationS, thumb)
	}, write)
}

func (s *Store) CommitSlideDownload(ctx context.Context, token string, asset Asset, slides []Slide, write func() error) error {
	return s.mirrorFiles(ctx, token, func(tx *sql.Tx) error {
		if err := replaceSlides(ctx, tx, asset.LectureID, slides); err != nil {
			return err
		}
		return putAsset(ctx, tx, asset)
	}, write)
}

// CommitMediaRemoval forgets local slide paths but keeps URLs for streaming.
func (s *Store) CommitMediaRemoval(ctx context.Context, token, lectureID, kind string, write func() error) error {
	return s.mirrorFiles(ctx, token, func(tx *sql.Tx) error {
		if kind == "slides" {
			if _, err := tx.ExecContext(ctx, `UPDATE slides SET path='' WHERE lecture_id=? AND path<>''`, lectureID); err != nil {
				return err
			}
		}
		return deleteAssets(ctx, tx, lectureID, kind)
	}, write)
}

func (s *Store) CommitCourseFiles(ctx context.Context, token string, assets []CourseAssetChange, notes []CourseNoteChange, write func() error) error {
	return s.mirrorFiles(ctx, token, func(tx *sql.Tx) error {
		for _, c := range assets {
			if a := c.Before; a != nil {
				if err := deleteAsset(ctx, tx, a.LectureID, a.Kind, a.Path); err != nil {
					return err
				}
			}
			if a := c.After; a != nil {
				if _, err := tx.ExecContext(ctx, `INSERT INTO assets(lecture_id,kind,path,bytes,created_at,meta_json) VALUES(?,?,?,?,?,?)`,
					a.LectureID, a.Kind, a.Path, a.Bytes, a.CreatedAt, string(a.Meta)); err != nil {
					return err
				}
			}
		}
		for _, n := range notes {
			r, err := tx.ExecContext(ctx, `UPDATE notes SET body=?,updated_at=? WHERE id=? AND path=? AND body=?`,
				n.After, now(), n.ID, n.Path, n.Before)
			if err != nil {
				return err
			}
			if count, err := r.RowsAffected(); err != nil || count != 1 {
				return sql.ErrNoRows
			}
		}
		return nil
	}, write)
}

func (s *Store) CoursewareAlias(ctx context.Context, previous string) (Asset, error) {
	return scanAsset(s.DB.QueryRowContext(ctx, `SELECT lecture_id,kind,path,bytes,created_at,meta_json FROM assets
	WHERE kind='courseware' AND json_valid(meta_json) AND EXISTS (
	  SELECT 1 FROM json_each(meta_json,'$.previous_paths') WHERE value=?
	) ORDER BY path LIMIT 1`, previous))
}

func (s *Store) CoursewareAt(ctx context.Context, lecture, path string) (Asset, error) {
	return s.AssetAt(ctx, lecture, "courseware", path)
}

func (s *Store) AssetAt(ctx context.Context, lecture, kind, path string) (Asset, error) {
	return scanAsset(s.DB.QueryRowContext(ctx, `SELECT lecture_id,kind,path,bytes,created_at,meta_json FROM assets
	WHERE kind=? AND lecture_id=? AND path=?`, kind, lecture, path))
}

func scanAsset(row interface{ Scan(...any) error }) (Asset, error) {
	var a Asset
	var meta string
	err := row.Scan(&a.LectureID, &a.Kind, &a.Path, &a.Bytes, &a.CreatedAt, &meta)
	a.Meta = []byte(meta)
	return a, err
}

// CourseVideos returns only candidates for local import retries, in the same
// order as Lectures followed by Assets for each lesson.
func (s *Store) CourseVideos(ctx context.Context, courseID string) ([]Asset, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT a.lecture_id,a.kind,a.path,a.bytes,a.created_at,a.meta_json
 FROM lectures l JOIN assets a ON a.lecture_id=l.id
 WHERE l.course_id=? AND a.kind='video'
 ORDER BY l.sort_order IS NULL,l.sort_order,l.begin_at DESC,l.id DESC,a.path`, courseID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []Asset
	for rows.Next() {
		asset, err := scanAsset(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, asset)
	}
	return out, rows.Err()
}

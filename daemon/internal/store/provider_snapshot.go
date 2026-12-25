package store

import (
	"context"
	"database/sql"
	"strings"
)

// Providers can list courses long before a learner downloads the first file.
// Persist only provider fields. Local directory bindings come from manifests.
type providerRows struct{ table, columns string }

var providerCourses = providerRows{"courses", "id,source,url,title,teacher,teachers_json,college,term,thumb,start_at,end_at,lecture_total,progress,last_sub_id,last_learn_at,synced_at"}
var providerLectures = providerRows{"lectures", "id,course_id,title,date,begin_at,end_at,lecturer,room,has_playback,url,synced_at"}

func (p providerRows) initialize(db *sql.DB) error {
	dest := "learning.provider_" + p.table
	_, err := db.Exec("CREATE TABLE IF NOT EXISTS " + dest + " AS SELECT " + p.columns + " FROM main." + p.table + " WHERE 0;" +
		"CREATE UNIQUE INDEX IF NOT EXISTS learning.provider_" + p.table + "_id ON provider_" + p.table + "(id);" +
		"INSERT OR IGNORE INTO " + dest + " SELECT " + p.columns + " FROM main." + p.table + " WHERE synced_at>0")
	return err
}

func (p providerRows) save(ctx context.Context, tx *sql.Tx, id string) error {
	_, err := tx.ExecContext(ctx, "INSERT OR REPLACE INTO learning.provider_"+p.table+" SELECT "+p.columns+" FROM main."+p.table+" WHERE id=?", id)
	return err
}

func (s *Store) RestoreProviderCatalog(ctx context.Context) error {
	tx, err := s.DB.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	for _, p := range []providerRows{providerCourses, providerLectures} {
		var updates []string
		for _, col := range strings.Split(p.columns, ",")[1:] {
			updates = append(updates, col+"=excluded."+col)
		}
		q := "INSERT INTO main." + p.table + "(" + p.columns + ") SELECT " + p.columns + " FROM learning.provider_" + p.table +
			" WHERE true ON CONFLICT(id) DO UPDATE SET " + strings.Join(updates, ",") + " WHERE excluded.synced_at>" + p.table + ".synced_at"
		if _, err := tx.ExecContext(ctx, q); err != nil {
			return err
		}
	}
	if _, err = tx.ExecContext(ctx, `
UPDATE lectures SET (duration_s,thumb) = (SELECT duration_s,thumb FROM device.provider_media m WHERE m.id=lectures.id)
 WHERE id IN (SELECT id FROM device.provider_media);
INSERT OR IGNORE INTO slides(lecture_id,idx,t_sec,is_key,remote_url,path)
 SELECT lecture_id,idx,t_sec,is_key,remote_url,'' FROM device.provider_slides
 WHERE lecture_id IN (SELECT id FROM lectures)
 AND NOT EXISTS(SELECT 1 FROM slides WHERE slides.lecture_id=provider_slides.lecture_id AND path<>'')`); err != nil {
		return err
	}
	return tx.Commit()
}

// Capture fields from an existing index once, before it can be discarded.
// Thereafter changes update the corresponding rows in the same transaction.
func (s *Store) captureProviderDetails() error {
	_, err := s.DB.Exec(`
INSERT OR IGNORE INTO device.provider_media SELECT id,duration_s,thumb FROM lectures WHERE duration_s>0 OR thumb<>'';
INSERT OR IGNORE INTO device.provider_slides SELECT lecture_id,idx,t_sec,is_key,remote_url FROM slides WHERE path='' AND remote_url<>'';
INSERT OR IGNORE INTO learning.note_origin SELECT id,created_at,pinned FROM notes;`)
	return err
}

func rememberRemoteSlides(ctx context.Context, q querier, id string) error {
	if _, err := q.ExecContext(ctx, "DELETE FROM device.provider_slides WHERE lecture_id=?", id); err != nil {
		return err
	}
	_, err := q.ExecContext(ctx, `INSERT INTO device.provider_slides
 SELECT lecture_id,idx,t_sec,is_key,remote_url FROM slides WHERE lecture_id=? AND path='' AND remote_url<>''`, id)
	return err
}

func (s *Store) updateDetails(ctx context.Context, fn func(*sql.Tx) error) error {
	tx, err := s.DB.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if err = fn(tx); err != nil {
		return err
	}
	return tx.Commit()
}

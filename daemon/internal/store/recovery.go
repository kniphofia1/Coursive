package store

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"net/url"
	"path/filepath"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"modernc.org/sqlite"
)

// Inspect the index separately so damage to an attached durable database
// can never be mistaken for a reason to replace the index.
func CheckIndex(ctx context.Context, name string) (damaged bool, err error) {
	st, err := vault.LstatExternal(name)
	if err != nil {
		return false, err
	}
	if !st.Mode().IsRegular() {
		return false, fmt.Errorf("invalid index file")
	}
	if st.Size() == 0 {
		return true, nil
	}
	abs, err := filepath.Abs(name)
	if err != nil {
		return false, err
	}
	p := filepath.ToSlash(abs)
	if !strings.HasPrefix(p, "/") {
		p = "/" + p
	}
	uri := url.URL{Scheme: "file", Path: p, RawQuery: "mode=ro&_pragma=busy_timeout(5000)"}
	db, err := sql.Open("sqlite", uri.String())
	if err != nil {
		return false, err
	}
	defer db.Close()
	var result string
	err = db.QueryRowContext(ctx, "PRAGMA quick_check(1)").Scan(&result)
	if err != nil {
		var e *sqlite.Error
		if errors.As(err, &e) && (e.Code()&255 == 11 || e.Code()&255 == 26) {
			return true, nil
		}
		return false, err
	}
	return result != "ok", nil
}

// PrepareIndex records rebuild intent before indexing. A killed process
// leaves a retry marker even though library.db exists on the next start.
func (s *Store) PrepareIndex(ctx context.Context, libraryID, version string, rebuild bool) (bool, error) {
	var checked string
	var pending bool
	err := s.DB.QueryRowContext(ctx, "SELECT verified_version,pending_rebuild FROM device.library_checks WHERE library_id=?", libraryID).Scan(&checked, &pending)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return false, err
	}
	if pending {
		rebuild = true
	}
	if rebuild {
		if _, err := s.DB.ExecContext(ctx, `INSERT INTO device.library_checks(library_id,pending_rebuild) VALUES(?,1)
    ON CONFLICT(library_id) DO UPDATE SET pending_rebuild=1`, libraryID); err != nil {
			return false, err
		}
	}
	if checked != version || rebuild || errors.Is(err, sql.ErrNoRows) {
		for _, schema := range []string{"device", "learning"} {
			var result string
			if e := s.DB.QueryRowContext(ctx, "PRAGMA "+schema+".quick_check(1)").Scan(&result); e != nil {
				return false, e
			}
			if result != "ok" {
				return false, fmt.Errorf("%s integrity check failed", schema)
			}
		}
	}
	return rebuild, nil
}

func (s *Store) ConfirmIndex(ctx context.Context, libraryID, version string) error {
	_, err := s.DB.ExecContext(ctx, `INSERT INTO device.library_checks(library_id,verified_version,pending_rebuild) VALUES(?,?,0)
 ON CONFLICT(library_id) DO UPDATE SET verified_version=excluded.verified_version,pending_rebuild=0
 WHERE verified_version<>excluded.verified_version OR pending_rebuild<>0`, libraryID, version)
	return err
}

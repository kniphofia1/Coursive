package store

import (
	"context"
	"database/sql"
	"errors"
)

func (s *Store) CloudReceipt(ctx context.Context, library, target string) (int64, string, error) {
	var cursor int64
	var receipt string
	err := s.DB.QueryRowContext(ctx, `SELECT cursor,receipt FROM device.sync_cursors WHERE library_id=? AND target_id=?`, library, target).Scan(&cursor, &receipt)
	if errors.Is(err, sql.ErrNoRows) {
		return 0, "", nil
	}
	return cursor, receipt, err
}

// Reconcile unacknowledged objects with a fresh immutable snapshot. An offline
// replacement must never resurrect the abandoned transfer's earlier contents.
func (s *Store) QueueCloud(ctx context.Context, library, target string, missing map[string]int64) error {
	tx, err := s.DB.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	rows, err := tx.QueryContext(ctx, `SELECT object_hash,size FROM device.sync_outbox WHERE library_id=? AND target_id=?`, library, target)
	if err != nil {
		return err
	}
	defer rows.Close()
	pending := map[string]int64{}
	for rows.Next() {
		var h string
		var size int64
		if err := rows.Scan(&h, &size); err != nil {
			return err
		}
		pending[h] = size
	}
	if err = rows.Err(); err != nil {
		return err
	}
	for h := range pending {
		if _, ok := missing[h]; !ok {
			if _, err = tx.ExecContext(ctx, `DELETE FROM device.sync_outbox WHERE library_id=? AND target_id=? AND object_hash=?`, library, target, h); err != nil {
				return err
			}
		}
	}
	for h, n := range missing {
		if old, ok := pending[h]; ok && old == n {
			continue
		}
		if _, err = tx.ExecContext(ctx, `INSERT OR REPLACE INTO device.sync_outbox(library_id,target_id,object_hash,size) VALUES(?,?,?,?)`, library, target, h, n); err != nil {
			return err
		}
	}
	return tx.Commit()
}

// Do not advance the cursor separately from the outbox acknowledgement.
func (s *Store) AckCloud(ctx context.Context, library, target string, cursor int64, receipt string) error {
	tx, err := s.DB.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err = tx.ExecContext(ctx, `INSERT INTO device.sync_cursors(library_id,target_id,cursor,receipt) VALUES(?,?,?,?)
 ON CONFLICT(library_id,target_id) DO UPDATE SET cursor=excluded.cursor, receipt=excluded.receipt`, library, target, cursor, receipt); err != nil {
		return err
	}
	if _, err = tx.ExecContext(ctx, `DELETE FROM device.sync_outbox WHERE library_id=? AND target_id=?`, library, target); err != nil {
		return err
	}
	return tx.Commit()
}

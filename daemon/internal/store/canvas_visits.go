package store

import (
	"context"
	"time"
)

type CanvasVisit struct {
	CanvasID string `json:"canvasId"`
	Kind     string `json:"kind"`
	ID       string `json:"id"`
	OpenedAt int64  `json:"opened_at"`
}

func (s *Store) VisitCanvas(ctx context.Context, kind, id, canvasID string) error {
	tx, err := s.DB.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	_, err = tx.ExecContext(ctx, `INSERT INTO canvas_visits(canvas_id,kind,id,opened_at) VALUES(?,?,?,MAX(?,COALESCE((
            SELECT MAX(CASE WHEN opened_at<100000000000 THEN opened_at*1000 ELSE opened_at END)+1 FROM canvas_visits
        ),0)))
        ON CONFLICT(canvas_id) DO UPDATE SET opened_at=excluded.opened_at`, canvasID, kind, id, time.Now().UnixMilli())
	if err != nil {
		return err
	}
	_, err = tx.ExecContext(ctx, `UPDATE canvas_summary SET last_opened_at=max(last_opened_at,(SELECT opened_at FROM canvas_visits WHERE canvas_id=?)) WHERE canvas_id=?`, canvasID, canvasID)
	if err != nil {
		return err
	}
	return tx.Commit()
}

// CanvasVisits includes playback history created before explicit canvas visits.
// Older libraries stored playback timestamps in seconds.
func (s *Store) CanvasVisits(ctx context.Context) ([]CanvasVisit, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT MAX(canvas_id),kind,id,MAX(at) AS last_use FROM (
		SELECT canvas_id,kind,id,CASE WHEN opened_at < 100000000000 THEN opened_at*1000 ELSE opened_at END AS at FROM canvas_visits
		UNION ALL
		SELECT '', 'lecture',lecture_id,CASE WHEN updated_at < 100000000000 THEN updated_at*1000 ELSE updated_at END FROM playback
	) GROUP BY kind,id ORDER BY last_use DESC,kind,id`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var visits []CanvasVisit
	for rows.Next() {
		var v CanvasVisit
		if err := rows.Scan(&v.CanvasID, &v.Kind, &v.ID, &v.OpenedAt); err != nil {
			return nil, err
		}
		visits = append(visits, v)
	}
	return visits, rows.Err()
}

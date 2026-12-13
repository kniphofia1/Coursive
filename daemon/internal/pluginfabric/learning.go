package pluginfabric

import "math"

// SRS is optional on both native and plugin objects. Times are Unix
// milliseconds. Scheduling and parameter choices belong to the provider.
type SRS struct {
	Algorithm  string   `json:"algorithm"`
	State      string   `json:"state"`
	Stability  float64  `json:"stability"`
	Difficulty float64  `json:"difficulty"`
	Due        int64    `json:"due_ms"`
	History    []Review `json:"history"`
}
type Review struct {
	At     int64 `json:"at_ms"`
	Rating int   `json:"rating"`
}

func (s *SRS) Valid() bool {
	if s == nil {
		return true
	}
	if s.Algorithm != "fsrs" || s.Due < 0 || s.Due > maxSafeInteger || s.History == nil || len(s.History) > 4096 || math.IsNaN(s.Stability) || math.IsNaN(s.Difficulty) || s.Stability < 0 || s.Stability > 36500 || s.Difficulty < 0 || s.Difficulty > 10 {
		return false
	}
	switch s.State {
	case "new":
		if len(s.History) != 0 {
			return false
		}
	case "learning", "review", "relearning":
		if s.Stability <= 0 || s.Difficulty < 1 || len(s.History) == 0 {
			return false
		}
	default:
		return false
	}
	var last int64
	for _, v := range s.History {
		if v.At < last || v.At > s.Due || v.Rating < 1 || v.Rating > 4 {
			return false
		}
		last = v.At
	}
	return true
}

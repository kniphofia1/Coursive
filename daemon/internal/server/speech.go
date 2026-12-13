package server

import (
	"net/http"

	"github.com/walkerkiller/coursive/daemon/internal/pluginfabric"
)

func (s *Server) speak(_ http.ResponseWriter, r *http.Request) (any, error) {
	var u pluginfabric.Utterance
	if err := decode(r, &u); err != nil {
		return nil, err
	}
	if !u.Valid() {
		return nil, badRequest("发音文本或语言无效")
	}
	return s.Speech.Speak(r.Context(), u), nil
}

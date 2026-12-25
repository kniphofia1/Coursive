package server

import (
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"time"

	dp "github.com/walkerkiller/coursive/daemon/internal/displayprofile"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

func (s *Server) profile(w http.ResponseWriter, r *http.Request) (any, error) {
	return s.displayProfile(w, r, false)
}
func (s *Server) profileAvatar(w http.ResponseWriter, r *http.Request) (any, error) {
	return s.displayProfile(w, r, true)
}

func (s *Server) displayProfile(w http.ResponseWriter, r *http.Request, avatar bool) (any, error) {
	if s.Data == nil {
		return nil, apiError{503, "学习资料目录尚未就绪"}
	}
	if r.Method == http.MethodPut && r.URL.Query().Get("adopt") == "1" && r.URL.Query().Get("expected_updated_at") != "0" {
		return nil, badRequest("仅可向空资料迁移")
	}
	var image []byte
	var proposed *dp.Profile
	if r.Method == http.MethodPut {
		limit := int64(dp.DocumentLimit)
		if avatar {
			limit = dp.AvatarLimit
		}
		b, err := io.ReadAll(http.MaxBytesReader(w, r.Body, limit))
		if err != nil {
			return nil, apiError{413, "个人资料超过大小上限"}
		}
		if avatar {
			image = b
			if _, _, err := dp.ImageName(b); err != nil {
				return nil, badRequest(err.Error())
			}
			header := r.Header.Get("X-Coursive-Profile")
			if header != "" {
				b, err = base64.StdEncoding.DecodeString(header)
				if err != nil {
					return nil, badRequest("资料编码无效")
				}
			} else {
				b = nil
			}
		}
		if !avatar || b != nil {
			p, err := dp.Decode(b)
			if err != nil {
				return nil, badRequest(err.Error())
			}
			proposed = &p
		}
	}
	dir := filepath.Join(s.Data.Roots.Data, "profile")
	var out any
	err := s.Data.WaitForLibraryWrite(r.Context(), func() error {
		info, err := os.Lstat(dir)
		if errors.Is(err, os.ErrNotExist) {
			if r.Method == http.MethodGet {
				if avatar {
					return apiError{404, "尚未设置图片头像"}
				}
				out = dp.Default()
				return nil
			}
			if err = os.Mkdir(dir, 0700); err != nil {
				return err
			}
		} else if err != nil {
			return err
		} else if !info.IsDir() {
			return badRequest("个人资料目录无效")
		}
		old := dp.Default()
		original, stored, err := dp.ReadLocal(filepath.Join(dir, dp.Document), dp.Document)
		if err == nil {
			old = stored
		} else if !errors.Is(err, os.ErrNotExist) {
			return err
		}
		if r.Method == http.MethodGet {
			if !avatar {
				out = old
				return nil
			}
			if old.Kind != "file" {
				return apiError{404, "尚未设置图片头像"}
			}
			b, _, err := dp.ReadLocal(filepath.Join(dir, old.Value), old.Value)
			if err != nil {
				return err
			}
			w.Header().Set("Content-Type", http.DetectContentType(b))
			w.Header().Set("Cache-Control", "no-store")
			_, err = w.Write(b)
			return err
		}
		if expected := r.URL.Query().Get("expected_updated_at"); expected != "" {
			v, err := strconv.ParseInt(expected, 10, 64)
			if err != nil {
				return badRequest("资料版本无效")
			}
			if old.UpdatedAt != v {
				return apiError{412, "资料已更新，请重新读取"}
			}
		}
		root, err := os.OpenRoot(dir)
		if err != nil {
			return err
		}
		defer root.Close()
		next := old
		if proposed != nil {
			next = *proposed
		}
		if avatar {
			name, _, _ := dp.ImageName(image)
			next.Kind = "file"
			next.Value = name
			if err := filecommit.PrivateBytes(root, name, image); err != nil {
				return err
			}
		} else if next.Kind == "file" {
			if _, _, err := dp.ReadLocal(filepath.Join(dir, next.Value), next.Value); err != nil {
				return badRequest("指定头像文件不可用")
			}
		}
		next.UpdatedAt = max(time.Now().UnixMilli(), old.UpdatedAt+1)
		if r.URL.Query().Get("adopt") == "1" {
			next.UpdatedAt = dp.AdoptedVersion
		}
		data, err := profileReplacement(original, next)
		if err != nil {
			return err
		}
		if err = filecommit.PrivateBytes(root, dp.Document, data); err != nil {
			return err
		}
		out = next
		if old.Kind == "file" && (next.Kind != "file" || old.Value != next.Value) {
			if err := root.Remove(old.Value); err != nil && !errors.Is(err, os.ErrNotExist) {
				slog.Warn("could not retire previous avatar after profile commit", "err", err)
			}
		}
		return nil
	})
	if err != nil {
		return nil, dataErr(err)
	}
	if r.Method == http.MethodPut {
		s.Bus.Publish("profile_changed", nil)
	}
	return out, nil
}

// Keep additive fields from newer peers when replacing the fields this client owns.
func profileReplacement(original []byte, next dp.Profile) ([]byte, error) {
	data, err := json.Marshal(next)
	if err != nil || len(original) == 0 {
		return data, err
	}
	var fields, known map[string]json.RawMessage
	if err := json.Unmarshal(original, &fields); err != nil {
		return nil, err
	}
	if err := json.Unmarshal(data, &known); err != nil {
		return nil, err
	}
	for k, v := range known {
		fields[k] = v
	}
	data, err = json.Marshal(fields)
	if len(data) > dp.DocumentLimit {
		return nil, badRequest("资料超过大小上限")
	}
	return data, err
}

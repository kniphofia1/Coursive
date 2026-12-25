package mineru

import (
	"context"
	"errors"
	"net/url"
)

type uploadReviewKey struct{}
type uploadReview struct {
	mode       string
	options    Options
	credential [32]byte
	authorize  func(context.Context, string) error
}

// ReviewUpload pins the provider recipe and asks for the resolved storage
// destination immediately before sending the private local snapshot.
func ReviewUpload(ctx context.Context, mode string, options Options, credential [32]byte, authorize func(context.Context, string) error) context.Context {
	return context.WithValue(ctx, uploadReviewKey{}, uploadReview{mode, options, credential, authorize})
}

// AuthorizeDirectUpload wraps ctx for a parse directly initiated by the local
// user (courseware parse jobs and the materials folder browser). It pins the
// current settings and credential, requires an HTTPS upload destination, and
// pins that URL across retries without overriding an existing stricter review.
func AuthorizeDirectUpload(ctx context.Context, st Status) context.Context {
	if _, ok := ctx.Value(uploadReviewKey{}).(uploadReview); ok {
		return ctx
	}
	var pinned string
	return ReviewUpload(ctx, st.Mode, st.Options, st.CredentialFingerprint, func(ctx context.Context, dst string) error {
		u, err := url.Parse(dst)
		if err != nil || u.Scheme != "https" || u.Hostname() == "" || u.User != nil || u.Fragment != "" {
			return errors.New("上传目标无效")
		}
		if pinned != "" && pinned != dst {
			return errors.New("上传目标发生变化")
		}
		pinned = dst
		return ctx.Err()
	})
}

func UploadRequestEndpoint(mode string) string {
	switch mode {
	case "precise":
		return preciseBase + "/file-urls/batch"
	case "flash":
		return flashBase + "/parse/file"
	}
	return ""
}

// CheckUploadReview verifies that ctx carries an upload review callback before
// any provider API request reserves an upload slot or consumes quota.
func CheckUploadReview(ctx context.Context) error {
	v, ok := ctx.Value(uploadReviewKey{}).(uploadReview)
	if !ok {
		return errors.New("缺少上传审批")
	}
	if v.authorize == nil {
		return errors.New("上传尚未获得同意")
	}
	return nil
}

func ConfirmUpload(ctx context.Context, destination string) error {
	if v, ok := ctx.Value(uploadReviewKey{}).(uploadReview); ok {
		if v.authorize == nil {
			return errors.New("上传尚未获得同意")
		}
		return v.authorize(ctx, destination)
	}
	return errors.New("缺少上传审批")
}

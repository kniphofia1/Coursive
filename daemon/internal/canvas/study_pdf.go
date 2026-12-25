package canvas

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"image/png"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strconv"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

// Windows ships PDFium and macOS ships a PDFKit helper. The Android Ubuntu workspace uses
// Poppler's documented CLI: https://manpages.ubuntu.com/manpages/noble/man1/pdftoppm.1.html
func renderStudyPDF(ctx context.Context, source, output string) error {
	ctx, cancel := context.WithTimeout(ctx, 2*time.Minute)
	defer cancel()
	if runtime.GOOS == "linux" {
		return RenderStudyPoppler(ctx, source, output)
	}
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	if runtime.GOOS == "windows" {
		_, err = StudyPDFCommand(ctx, filepath.Join(filepath.Dir(exe), "pdf-notes", "coursive-pdf-notes.exe"), "study", source, output)
		return err
	}
	_, err = StudyPDFCommand(ctx, filepath.Join(filepath.Dir(exe), "coursive-study-pdf"), source, output)
	return err
}

type RasterPage struct {
	File   string `json:"file"`
	Width  int    `json:"width"`
	Height int    `json:"height"`
	Text   string `json:"text"`
}

// limitedPDFOutput stops malformed files or tools from allocating unbounded output.
type LimitedPDFOutput struct{ bytes.Buffer }

func (w *LimitedPDFOutput) Write(p []byte) (int, error) {
	if w.Len()+len(p) > 1<<20 {
		return 0, ErrStudyLimit
	}
	return w.Buffer.Write(p)
}

func StudyPDFCommand(ctx context.Context, name string, args ...string) ([]byte, error) {
	return studyPDFCommandFiles(ctx, nil, name, args...)
}

func studyPDFCommandFiles(ctx context.Context, files []*os.File, name string, args ...string) ([]byte, error) {
	cmd := exec.CommandContext(ctx, name, args...)
	cmd.ExtraFiles = files
	cmd.Env = append(os.Environ(), "LC_ALL=C")
	var out LimitedPDFOutput
	cmd.Stdout, cmd.Stderr = &out, io.Discard
	if err := cmd.Run(); err != nil {
		var exited *exec.ExitError
		helper := filepath.Base(name)
		missingPDFium := helper == "coursive-pdf-notes.exe" && errors.As(err, &exited) && exited.ExitCode() == 69
		if missingPDFium || errors.Is(err, exec.ErrNotFound) || errors.Is(err, os.ErrNotExist) {
			return nil, fmt.Errorf("PDF 组件不可用：请打开首页「功能准备」或设置 → 诊断检查当前平台的 PDF 组件")
		}
		if ctx.Err() != nil {
			return nil, fmt.Errorf("PDF 处理超时或已取消：%w", ctx.Err())
		}
		// Bundled PDF helpers reserve exit 65 for page limits.
		if (helper == "coursive-study-pdf" || helper == "coursive-pdf-notes.exe") && errors.As(err, &exited) && exited.ExitCode() == 65 {
			return nil, ErrStudyLimit
		}
		// Tool output can contain the document's text or filesystem paths.
		return nil, fmt.Errorf("%w：PDF 处理失败，文件可能损坏、加密或超过限制", ErrStudyInvalid)
	}
	return out.Bytes(), nil
}

var studyPDFPages = regexp.MustCompile(`(?m)^Pages:\s+([0-9]+)\s*$`)

func RenderStudyPoppler(ctx context.Context, source, output string) error {
	for _, tool := range []string{"pdfinfo", "pdftoppm", "pdftotext"} {
		if _, err := exec.LookPath(tool); err != nil {
			return fmt.Errorf("PDF 组件未安装：请到首页「功能准备」或设置 → 诊断查看 Poppler 安装说明")
		}
	}
	info, err := StudyPDFCommand(ctx, "pdfinfo", source)
	if err != nil {
		return err
	}
	m := studyPDFPages.FindSubmatch(info)
	if len(m) != 2 {
		return ErrStudyInvalid
	}
	n, _ := strconv.Atoi(string(m[1]))
	if n < 1 || n > 100 {
		return fmt.Errorf("%w：PDF 须为 1–100 页，请拆分后导入", ErrStudyLimit)
	}
	pages := make([]RasterPage, 0, n)
	var total int64
	for page := 1; page <= n; page++ {
		number := strconv.Itoa(page)
		file := "page-" + number + ".png"
		prefix := filepath.Join(output, "page-"+number)
		// Render one page at a time, with at most 1400px on either axis.
		if _, err = StudyPDFCommand(ctx, "pdftoppm", "-f", number, "-l", number, "-singlefile", "-scale-to", "1400", "-png", source, prefix); err != nil {
			return err
		}
		f, err := os.Open(prefix + ".png")
		if err != nil {
			return err
		}
		cfg, decodeErr := png.DecodeConfig(io.LimitReader(f, 1<<20))
		st, statErr := f.Stat()
		f.Close()
		if decodeErr != nil || statErr != nil || cfg.Width < 1 || cfg.Height < 1 || cfg.Width > 1400 || cfg.Height > 1400 {
			return ErrStudyLimit
		}
		total += st.Size()
		if total > StudyAssetLimit {
			return ErrStudyLimit
		}
		text, err := StudyPDFCommand(ctx, "pdftotext", "-f", number, "-l", number, "-enc", "UTF-8", source, "-")
		if err != nil {
			return err
		}
		if len(text) > 800000 {
			return ErrStudyLimit
		}
		pages = append(pages, RasterPage{file, cfg.Width, cfg.Height, string(text)})
	}
	b, err := json.Marshal(pages)
	if err != nil {
		return err
	}
	return vault.WriteInput(output, "pages.json", b)
}

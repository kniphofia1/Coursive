package portable

// WidgetFallback intentionally excludes source and private interaction state.
func WidgetFallback(format string) string {
	if format == "svg" {
		return "SVG 矢量图卡，请在 Coursive 中查看原图。"
	}
	return "HTML 交互演示，请在 Coursive 中打开并运行。"
}

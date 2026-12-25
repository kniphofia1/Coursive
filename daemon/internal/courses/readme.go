package courses

import (
	"errors"
	"log"
	"os"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

// The generated guide documents the portable records, not machine paths.
const readme = `# Coursive 资料库

library-format.json 记录格式版本和资料库标识。每个空间的空间文件记录标题、状态、课程来源和日程。目录名用于跨设备定位，请保留原名。

    spaces/<space-key>/
      space.json
      materials/                  原始文件、笔记、字幕与录像
      canvases/<canvas-key>/
        canvas.json               画布标识、标题与时间
        study-parts/              卡片、笔迹和版本历史
      conversations/              对话与来源
      quizzes/                    测验与作答

## 阅读资料

先从 space.json 获取课程与课次的对应关系，再读 materials 下的讲义和 transcript.md。需要精确定位时，使用 transcript.srt 的毫秒时间或课件的一基页码。画布引用使用空间内相对路径。

- coursive://space/<spaceId> 打开空间。
- coursive://canvas/<canvasId>/<objectId> 定位卡片。
- coursive://material/<materialId>?page=3 打开课件第 3 页。
- coursive://material/<materialId>?start_ms=723000 定位录像。

## 交互式学习内容

讲义、对话与画布文字卡中的 ui:* 围栏是 Markdown 原文。ui:steps 记录推导，ui:plot 记录函数和参数，ui:ref 只指向已有的测验、时间轴或插件内容。编辑或同步时请保留围栏。导出 Markdown 时，应用会把组件转换为列表、公式、表格或标题，省略对话操作按钮。

画布文档保持第 9 版。卡片 responses 中以 _ui. 开头的键保存展开、作答和滑块等状态。读取卡片正文、整理学习笔记或准备模型上下文时，请跳过这些键。

## 备份与索引

library.db 是可重建的索引。device.db 保存本机设置、任务队列和视口。learning.db 保存播放进度、书签、画布访问与课程偏好。请勿删除后两者。请通过应用完成备份和恢复。

Obsidian 导出按空间和课次组织 Markdown，保留字幕、画布文字与附件链接。视频保留在原资料库中。
`

func (l *Service) writeReadme() {
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		log.Print("library: cannot open root for optional guide")
		return
	}
	defer root.Close()
	// A guide is optional. Even an older generated copy may contain user edits.
	if _, err := root.Lstat("README.md"); err == nil {
		return
	} else if !errors.Is(err, os.ErrNotExist) {
		log.Print("library: cannot check optional guide")
		return
	}
	if err := filecommit.Create(root, "README.md", strings.NewReader(readme), 0644); err != nil && !errors.Is(err, os.ErrExist) {
		log.Print("library: cannot create optional guide")
	}
}

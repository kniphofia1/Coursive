<a id="readme-top"></a>

<div align="right">
<a href="README.md">English</a> | <strong>简体中文</strong>
</div>

<div align="center">

<h1>Coursive</h1>

<p><strong>本地优先、按空间组织的个人学习工作台</strong><br />
<sub>把文档、音视频和手写笔记放在一张画布上，用可撤销的助手操作和插件扩展学习流程</sub></p>

<p>
<a href="https://github.com/WALKERKILLER/Coursive/stargazers"><img height="22" src="https://m3-markdown-badges.vercel.app/stars/3/3/WALKERKILLER/Coursive" alt="Stars" /></a>
&nbsp;
<a href="https://flutter.dev"><img height="22" src="https://ziadoua.github.io/m3-Markdown-Badges/badges/Flutter/flutter3.svg" alt="Flutter" /></a>
&nbsp;
<a href="https://go.dev"><img height="22" src="https://ziadoua.github.io/m3-Markdown-Badges/badges/Go/go3.svg" alt="Go" /></a>
&nbsp;
<a href="https://nodejs.org"><img height="22" src="https://ziadoua.github.io/m3-Markdown-Badges/badges/NodeJS/nodejs3.svg" alt="Node.js" /></a>
&nbsp;
<a href="LICENSE"><img height="22" src=".github/badges/licence-agplv3.svg" alt="AGPL-3.0" /></a>
</p>

<p>
<img height="22" src="https://ziadoua.github.io/m3-Markdown-Badges/badges/Linux/linux3.svg" alt="Linux" />
&nbsp;
<img height="22" src="https://ziadoua.github.io/m3-Markdown-Badges/badges/Windows/windows3.svg" alt="Windows" />
&nbsp;
<img height="22" src="https://ziadoua.github.io/m3-Markdown-Badges/badges/macOS/macos3.svg" alt="macOS" />
&nbsp;
<img height="22" src="https://ziadoua.github.io/m3-Markdown-Badges/badges/Android/android3.svg" alt="Android" />
</p>

<a href="assets/brand/social/coursive-social-1280x640.png?v=3604f8dd">
<img src="assets/brand/social/coursive-social-1280x640.png?v=3604f8dd" alt="Coursive 预览" width="92%" />
</a>

<p>
<sub><em>访问<a href="https://co.ryusel.com/zh-cn/">官网</a> · 阅读<a href="docs/overview.md">文档</a> · 浏览<a href="https://github.com/WALKERKILLER/coursive-plugins">插件</a> · 参与<a href="https://github.com/WALKERKILLER/Coursive/discussions">讨论</a></em></sub>
</p>
<br />

</div>

## 从一份资料开始

打开 Coursive 就能导入 PDF、讲义、词书、音频或视频，也能直接新建空白画布。无需建课、注册或配置模型。默认的个人空间会收好你的资料、画布和对话。Coursive 这个名字来自 course（课程）与 cursive（连笔字）。

- **空间**。一门课是带课表、教学周、课次和平台关联能力的空间。课程可以从空白或单份文档开始。按视频生成课次时，视频、字幕、课件和默认画布组成一份带时间轴的资料。
- **统一卡片**。把原文选区、图像、手写笔记和复习卡连起来。出处可以回到原文或时间点。即使停用插件，画布仍能展示并导出保留的内容。
- **小 C**。连接模型后，从全局或画布提问。粘贴文件、查看本轮上下文和工具步骤，随时停止回答。编辑旧问题或重新生成后可以切回原分支。切换分支不会撤销已经执行的修改，有撤销记录的操作可单独撤销。
- **资料与隐私**。聊天附件默认不出现在资料库。预览后可以保存为独立资料或放进画布。按需启用存储同步，超过 20 MiB 的聊天附件仅保留在本机。使用云端模型时，发送的内容会交给所选服务商处理。
- **日程**。手动创建、预览导入 .ics 文件，或同步课程作业。在应用变更前查看改期、取消和本地备注冲突。小 C 建议的日期由你确认。
- **插件**。在「来源 → 插件示例」里离线浏览小 C 工作流（Skill）、卡片、视图、选区动作、资料源、计算服务、自动化和连接器。预览示例不会安装代码。安装取决于当前平台、已验证的包和你的授权。通用示例展示课程与作业、录播与课件、视频字幕导入和阅读清单同步。实际来源由外部目录提供，Android 兼容性以本地运行环境检测为准。

阅读[产品理念](docs/product-philosophy.md)与[使用和架构索引](docs/overview.md)。下载、转写、识字和同步的进度集中在任务入口，定时任务在设置的自动化中管理。

## 安装

### 下载

[官网](https://co.ryusel.com/zh-cn/)会按你的系统给出对应的安装包，并选最快的下载线路。每个正式版和预发布版的安装包也都在 [Releases](https://github.com/WALKERKILLER/Coursive/releases) 页面；`latest` 版本以固定文件名保存当前版本的安装包，例如 `releases/download/latest/coursive-windows-x64-setup.exe`（见[发布规则](docs/release-policy.md#the-latest-channel)）。

- **Linux**：AppImage、deb、rpm、Arch 软件包和 tar 包，支持 x64 和 arm64。
- **Windows**：安装程序和免安装 zip 包。
- **macOS**：dmg 和 zip 包。应用未经公证，首次打开时请右键点按应用并选择「打开」。
- **Android**：每种 ABI 一个 APK（arm64-v8a、x86_64）。
- **iPadOS** 提供独立的实验性 [IPA 构建流程](.github/workflows/ios-ipa.yml)，使用嵌入式宿主和系统文件选择器。桌面原生插件不可直接运行。仓库未提供通用 iPhone 或浏览器发行包。

### 从源码构建

```bash
git clone https://github.com/WALKERKILLER/Coursive.git
cd Coursive
# Linux：需要 Go 1.27、Node.js 22+、Flutter 3.47.7、ffmpeg 以及 GTK 3 和 libmpv 开发包
(cd daemon && go build -trimpath -o bin/coursive-daemon ./cmd/coursive-daemon)
(cd agent && npm ci)
(cd app && flutter build linux --release)
./app/build/linux/x64/release/bundle/coursive
```

工具链、其他平台和测试命令见 [docs/development.md](docs/development.md) 与 [AGENTS.md](AGENTS.md#commands)。官网用 `cd site && npm ci && npm run build` 构建。

## 目录结构

```text
Coursive/
├── .agents/skills/     # 供贡献者和智能体使用的审查、决策与治理流程
├── .github/            # CI、Issue 模板和 Pull Request 模板
├── .repo-seed/         # 治理清单
├── agent/              # 助手宿主（Node.js）
├── app/                # 桌面端、Android 和 iPadOS 的 Flutter 应用
├── assets/brand/       # Logo 原图和全部导出图标
├── daemon/             # 本机守护进程（Go）：课程库、任务、凭据库、插件与来源
├── docs/
│   ├── decisions/      # 架构与流程决策（MADR）
│   ├── postmortems/    # 事故复盘，每篇都连到防护措施
│   └── specs/          # 变更契约：Draft → Approved → Implemented
├── scripts/            # 治理检查、发布脚本和品牌素材导出脚本
└── site/               # 官网（Astro），发布到 GitHub Pages
```

应用、守护进程和助手宿主三者的关系见 [docs/architecture.md](docs/architecture.md)。

## 插件、模型与登录

本地学习功能无需账号。连接课程平台时，在插件发现页查看来源的兼容性和权限。外部课程访问由[来源插件](docs/specs/0024-source-provider-plugins.md)提供。移除插件后已导入的资料会保留。守护进程加密保存来源凭据。

[插件仓库](https://github.com/WALKERKILLER/coursive-plugins)维护分发包、签名索引与镜像列表。客户端区分随应用提供的插件、签名索引、离线预览和额外的第三方目录。[安装校验](docs/specs/0025-plugin-marketplace.md)独立于下载镜像。

模型设置按服务商组织。OpenAI 支持账号订阅与 API Key 两种方式。需要明确选择计费方式，订阅失效时不会自动切换至付费密钥。其他服务商只显示已支持的连接方式。

## 参与贡献

请先阅读 [CONTRIBUTING.md](CONTRIBUTING.md) 和 [AGENTS.md](AGENTS.md)。人类贡献者和 AI 遵循同一套规则，每次提交前都要运行 `node scripts/run-gates.mjs`。插件作者请从 [coursive-plugins](https://github.com/WALKERKILLER/coursive-plugins) 开始。

## 社区

**反馈**：

- 在 [Issues](https://github.com/WALKERKILLER/Coursive/issues/new/choose) 报告问题、提出建议。
- 在 [Discussions](https://github.com/WALKERKILLER/Coursive/discussions) 提问、分享用法。
- 安全漏洞请按 [SECURITY.md](SECURITY.md) 私下报告。

**致谢**：

- 感谢每一位提交随迁移历史一同保留的贡献者。

**技术栈**：

- [Flutter](https://flutter.dev)、[Go](https://go.dev) 和 [Node.js](https://nodejs.org)。
- 助手运行时使用 [Pi](https://github.com/earendil-works/pi)，本地语音识别使用 [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx)。

## 许可证

Coursive 采用 [GNU Affero 通用公共许可证第 3 版（仅此版本）](LICENSE)（`AGPL-3.0-only`）。商业许可联系方式和贡献者授权条款见[英文 README](README.md#license)。

---

<div align="right">
<a href="#readme-top">↑ 回到顶部</a>
</div>

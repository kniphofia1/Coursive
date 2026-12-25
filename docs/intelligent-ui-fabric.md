# Coursive Intelligent UI Fabric 层产品需求与架构设计（PRD）

> **设计参考**
> 适用仓库：[WALKERKILLER/Coursive](https://github.com/WALKERKILLER/Coursive)
> 协议契约：[0053-intelligent-ui-fabric-protocol.md](specs/0053-intelligent-ui-fabric-protocol.md) · [0054-intelligent-ui-fabric-surfaces.md](specs/0054-intelligent-ui-fabric-surfaces.md)
> 架构决策：[decision 0125](decisions/0125-markdown-native-intelligent-ui-fabric.md)
> 跟踪 Epic：[Epic #173](https://github.com/WALKERKILLER/Coursive/issues/173)（子任务 [#174](https://github.com/WALKERKILLER/Coursive/issues/174)–[#181](https://github.com/WALKERKILLER/Coursive/issues/181)）
> 目标读者：产品负责人、Flutter/Go/Node.js 开发者、Agent 工程师、代码审查者。

本文件记录 Coursive Intelligent UI Fabric 层的产品调研、协议设计、双界面交互策略、源码切入点与分期交付计划，供跨端研发与交接参考。可观察契约以两份 Spec 为准。

---

## 1. 使用场景

学生可以在回复到达时展开推导、调整函数参数、检查答案，再把要保留的内容钉到画布。助手、抽屉和画布对话卡经[共享聊天入口](../app/lib/features/chat/chat_citations.dart)渲染同一份 Markdown。画布和精读器使用相同的原生组件，但分别处理笔墨、缩放和划词定位。

组件只接收宿主已有的能力。选择一步追问时，抽屉显示所引用的原文，学生决定何时发送。保存组件状态不会改变原文。需要分享时，应用根据[协议](specs/0053-intelligent-ui-fabric-protocol.md)将交互内容转换为普通 Markdown。

---

## 2. 开源与业界方案调研

规划 Intelligent UI Fabric 层前，我们调研了当前主流的 5 类生成式 UI 协议与实现，并按 Coursive 的硬约束（Token 效率、Markdown 原生保真、Flutter 跨端原生渲染、离线与导出退化、本地安全）进行横评。

### 2.1 主流方案对比矩阵

| 方案 | 协议与载体 | Token 效率 | 流式渲染 | Markdown 原生保真 | 安全模型 | Flutter 适配 | 对 Coursive 的启发与短板 |
|---|---|---|---|---|---|---|---|
| **Google A2UI** ([a2ui-project/a2ui](https://github.com/a2ui-project/a2ui) + [genui](https://pub.dev/packages/genui)) | JSONL + 扁平邻接表 + 独立 `DataModel` | 低（JSON 键名、引号、ID 引用占比高） | 高（逐行 JSONL 增量挂载） | 否（全量结构化消息，非 Markdown） | 客户端白名单 `Catalog`，无代码执行 | 官方提供 `genui` / `genui_a2ui` | **借鉴**：客户端组件目录与本地反应式 `DataModel` 解耦交互态与 LLM；**舍弃**：JSONL 体积大且破坏 `.md` 存储格式。 |
| **Thesys OpenUI** ([thesysdev/openui](https://github.com/thesysdev/openui) / OpenUI Lang) | 行式位置语法 DSL（如 `root = Stack(...)`） | **极高**（较 JSON 省 **50%–67% Token**） | 高（逐行流式解析，先出骨架后填数据） | 否（独立 DSL，非通用 Markdown） | Zod Schema 驱动组件白名单 | 社区多端方案，无官方 Flutter 完整套件 | **借鉴**：行式、免引号、免深层嵌套语法，压低 Token 成本和首帧延迟；**舍弃**：整篇回复改写为 DSL 会丧失外部 Markdown 编辑器可读性。 |
| **ChatGPT Intelligent UI** (DIL + `fallbackMarkdown`) | Markdown 正文混排轻量组件标签 + 本地状态 + `fallbackMarkdown` | 中高（正文仍为 Markdown，仅交互块用标签） | 高（服务端编译流式输出） | 部分（靠后端额外生成纯 Markdown 降级稿） | 服务端编译 + 客户端受限运行时 | 闭源，面向 Web 端 | **借鉴**：正文与交互组件混排、滑块和选项本地响应、提供纯 Markdown 降级稿；**舍弃**：无需重型 JS 编译器，改由客户端直接解析并由 `portable.go` 确定性降级。 |
| **Vercel `json-render`** ([vercel-labs/json-render](https://github.com/vercel-labs/json-render)) | JSON Spec + RFC 6902 JSON Patch (JSONL) | 低（补丁路径与 JSON 结构冗余） | 高（增量 Patch） | 否（纯 JSON） | 类型化组件目录 | 面向 React/Web 生态 | **借鉴**：对局部状态更新采用增量补丁思想（与 Coursive Spec 0032 `statePatch` 一致）。 |
| **AG-UI / MCP-UI** ([ag-ui.com](https://ag-ui.com/) / [mcpui.dev](https://mcpui.dev/)) | 事件流传输协议 + 沙箱 iframe / WebView | 取决于工具返回 | 高（事件流） | 否（HTML/iframe 负载） | iframe 沙箱 + CSP + Bridge | 依赖 WebView | **定位区分**：与 Coursive 现有的 Spec 0032 L3 Isolated Web UI 同构，适合重型第三方插件，不适合轻量高频的日常教学输出。 |

### 2.2 选型

对话、画布卡片和笔记保留 Markdown。客户端先识别常用 Markdown 模式，再按需渲染教学围栏。已有工具结果通过短引用挂载。选型依据和备选方案见[决策 0125](decisions/0125-markdown-native-intelligent-ui-fabric.md)。

---

## 3. 产品目标、非目标与设计护栏

### 3.1 产品目标

1. **低消耗**：日常普通问答新增系统提示词开销控制在 **≤ 280 tokens**；输出一个交互式组件块（如 4 步推导或 3 题快测）的结构开销较等价 JSON 降低 **≥ 60%**。
2. **格式不变**：所有消息和画布文本卡的持久化内容仍是纯 UTF-8 Markdown，可直接用外部文本编辑器打开阅读，且不破坏现有 `StudyDocument` 格式版本（保持 v9）。
3. **流式无抖动**：在普通 Markdown 渲染前扫描教学围栏，在 `closed == false` 阶段逐行渲染组件骨架和已到达条目，用户无需等整块输出完毕。
4. **双界面各司其职**：侧栏承担高交互、临时探索；画布承担空间持久化、可手写批注、可回溯引用和缩放流畅。
5. **证据与安全保障**：组件内部完整支持 `[[e:ID]]` 证据角标和 `[mm:ss]` 时间戳芯片；零任意 HTML/JS 执行。

### 3.2 非目标（本阶段不做）

- 不允许模型直接输出任意 HTML、CSS、JavaScript 或可执行 Dart 代码（遵守 [canvas-agent.mjs](../agent/src/canvas-agent.mjs) 与 [spec 0032](specs/0032-ui-extension-protocol.md)）。
- 教学组件使用原生控件，离线渲染不依赖 WebView。
- 不替代现有的持久化练习系统（`create_quiz` / `create_canvas_quiz`）或插件重型页面（Spec 0032 L3 Web UI）。
- 不自动将对话中的 UI 块写入画布；用户必须显式点击「钉到画布」或接受提案（遵守 [AGENTS.md](../AGENTS.md) 与 [spec 0040](specs/0040-canvas-ai-drawer-and-layered-memory.md) 审批规则）。

### 3.3 硬性护栏（遵循仓库规则）

- **凭据与隐私**：UI Fabric 组件不可发起外网请求，不接受远程图片（沿用 `allowRemoteImages: false`），外部链接仅通过 `openPlainLink` 白名单（`http/https/mailto`）确认后打开。
- **撤销与原子性**：从侧栏提取单个组件钉到画布，必须进入 `StudyDocument.checkpoint()` 撤销栈，支持 `Cmd/Ctrl+Z` 一步撤回。
- **证据不可伪造**：[canvas-agent.mjs](../agent/src/canvas-agent.mjs) 中的 `invalidQuotations` 必须继续校验 `ui:*` 块内的直接引文，不能因属于代码围栏而跳过核验。
- **笔墨优先**：画布处于钢笔、橡皮、平移、框选或双指缩放态时，卡片内所有 UI Fabric 控件必须让出命中测试，保证书写不误触。

---

## 4. Intelligent UI Fabric 架构设计

### 4.1 端到端数据流架构

```mermaid
flowchart TD
    LLM["LLM 流式输出 (Markdown 与 ui 围栏)"] --> Agent["Agent Host (agent/src)"]
    Agent -->|"引文核验 / 证据组装 / 历史压缩"| Store["Markdown 原文持久化 (对话与画布卡片)"]
    Store --> Parser["Fabric 增量解析器 (ui_fabric/fabric_parser.dart)"]
    Store --> Export["Portable 确定性降级器 (portable.go)"]
    Parser -->|"Tier 0 / Tier 1 / Tier 2"| Registry["UI Fabric 组件目录与数学求值器"]
    Registry --> Policy{"Surface Policy Adapter"}
    Policy -->|"侧栏抽屉与全局助手"| Sidebar["Sidebar Surface (流式交互 / 临时态 / 钉到画布)"]
    Policy -->|"学习画布卡片"| Canvas["Canvas Surface (笔墨优先 / responses 持久态 / 缩放 LOD)"]
    Policy -->|"全屏精读模式"| Reader["Focus Reader Surface (宽屏双栏 / 划词旁注)"]
    Export -->|"Obsidian / Notion / .md"| PlainMD["纯标准 Markdown 产出"]
```

### 4.2 三层渐进增强协议（Tier 0 / Tier 1 / Tier 2）

#### Tier 0：零额外 Token 的标准 Markdown 语义升格

不增加任何提示词负担，客户端在 `CoursiveMarkdown` 中自动识别并美化模型天然输出的标准语法：

| Markdown 语法 | 升格后的原生 Flutter 组件 | 交互能力 |
|---|---|---|
| `> [!theorem] 标题`（支持 `theorem`、`proof`、`pitfall`、`tip`、`example`、`warning`） | 语义化知识卡片（Material 3 tonal surface + 左侧色条 + 图标） | 支持折叠/展开（`> [!proof]- 标题` 默认收起） |
| `<details><summary>提示/推导</summary>...</details>` | 交互式渐进揭示卡片（M3 Expressive 展开动效） | 点击逐层展开，记住展开态 |
| 标准 GFM 表格（表头和至少两行数据） | 增强数据表（横向滚动容器 + 粘性表头） | 点击列头排序、关键词过滤、复制单行 |
| 任务列表 `- [ ]` / `- [x]` | 交互式学习清单 | 点击勾选，记录进度（侧栏存内存，画布存 `responses`） |

#### Tier 1：行式微 DSL 围栏协议（`ui:<kind>` 围栏块）

借鉴 OpenUI Lang 的行式结构与 YAML-lite 的人类可读性，定义统一的微 DSL 语法骨架：

- **围栏语言标识**：使用标准三反引号代码围栏，语言标记写为 `ui:<kind>`（可附轻量参数，例如 `ui:steps title="洛必达法则推导"`）。
- **语法规则**：
  1. 块前部为可选的 `key: value` 元数据行（允许中文冒号 `：` 自动容错）。
  2. 空行或 `---` 后进入条目体；条目以 `- `、`1. ` 或竖线 `|` 分隔，无需双引号、大括号或末尾逗号。
  3. 单元格和条目内直接支持行内 Markdown、LaTeX（`$...$`）、时间戳（`[12:48]`）和宿主证据角标（`[[e:e3]]`），**无需任何转义**。
  4. 容错原则：流式未闭合时按已收到的完整行渲染；单行格式异常时将该行回退为普通文本，绝不抛出整块红屏错误。

以下是 `ui:plot` 围栏的正文示例。参数行依次给出默认值、上下界、步长和显示名称。

```text
title: 正态分布密度函数
expr: exp(-((x - mu)^2) / (2 * sigma^2)) / (sigma * sqrt(2 * pi))
x: -5..5
param mu: 0 (-3..3, 0.5) 均值 μ
param sigma: 1 (0.4..2.5, 0.1) 标准差 σ
note: 拖动 σ 观察曲线「高瘦」与「矮胖」的变化 [[e:e2]]
```

即便在不支持渲染的纯文本编辑器中打开，这段内容依然清晰可读，直接交代了公式、参数范围和结论。

#### Tier 2：工具数据绑定层（`ui:ref` 围栏块与 Plugin Fabric 协同）

当工具已经产生完整结构化数据时（例如 `create_canvas_quiz` 返回 `quiz_id`、`generate_timeline` 返回章节列表、v3 插件返回声明式文档），模型无需把数据再复述一遍。使用语言标记为 `ui:ref` 的三反引号围栏，正文如下：

```text
kind: quiz
id: qz_9f2a1c
title: 本节特征值随堂测验
```

也可以把正文简写为 `kind: quiz id: qz_9f2a1c`。聊天宿主在本轮工具结果或当前画布可见的实体中查找，插件引用还要核对启用状态和视图声明。找不到时显示不可用提示。原有 `coursive-view` 仍由[插件入口](../app/lib/features/plugins/plugin_views.dart)校验。

---

## 5. 核心学习组件目录（Component Catalog v1）

### 5.1 核心学习组件规范

v1 版本聚焦 8 个最高频、最贴合录播课与画布学习的原生组件，按学习场景划分：

| 组件标识 | 中文名 | 典型学习场景 | 紧凑微 DSL 结构说明 | 本地反应式交互 | 纯 Markdown 降级产物（`portable.go`） |
|---|---|---|---|---|---|
| `ui:steps` | 分步推导卡 | 数学证明、算法执行过程、解题步骤 | `title:` + 编号行（步骤名与正文用竖线分隔，支持公式与 `[[e:ID]]`） | 逐条展开/全部展开、进度条、标记「此步不懂」一键带入侧栏追问 | 标准有序列表（`1. **步骤名**：正文`） |
| `ui:formula` | 变量探索卡 | 物理/工程/统计公式拆解与代值验算 | `tex:` + `expr:` + `param 变量: 默认 (最小..最大, 步长) 含义` | 拖动滑块实时重算结果，可重置参数 | 块级 LaTeX 公式 + 参数说明无序列表 |
| `ui:plot` | 交互函数图 | 函数性质、微积分导数/面积、分布形态、对比曲线 | `expr:`（可多条曲线）+ `x: a..b` + `param ...` + `mark:` | `CustomPainter` 绘制多曲线和标记点，触摸或悬停可读坐标 | 公式块 + 参数范围与图注 |
| `ui:check` | 随堂快测 | 讲完概念后的 1–3 道即时自查（单选/判断/挖空） | `q:` + `a: 选项`（`*` 标正确项）+ `why: 解析` | 即时判分与解析，结果只保存在组件状态中 | 题目 + 选项列表 + 引用块答案与解析 |
| `ui:cards` | 概念翻翻卡 | 术语定义、易混定理、外语/公式记忆 | 每行一卡，正面与背面用竖线分隔（支持公式与时间戳） | 共享 3D 翻面，键盘左右切换，减少动效时淡入淡出 | 标准两列 GFM 表格（概念 / 说明） |
| `ui:compare` | 多项对比矩阵 | 两种算法/协议/定理的优缺点与适用条件对比 | `cols:` 定义列头（竖线分隔）+ 数据行 + `verdict:` 一句话选型 | 点击高亮差异项、窄栏自动切“按项切换卡片模式”、宽栏切表格 | 标准 GFM 表格 + 底部引用结论 |
| `ui:flow` | 结构流程图 | 状态机、系统调用链、解题决策树、因果关系 | `dir: TB` 或 `LR` + `A[名称] -> B[名称]: 边说明` + 节点关联 `[mm:ss]` | 原生布局渲染、点击节点高亮前后驱路径、点击关联时间戳直接跳播 | 有序箭头清单 |
| `ui:actions` | 快捷引导条 | 助手与抽屉可推荐追问、打开来源或跳播 | `- ask: 追问文案` / `- seek: 12:48 回到讲解` | 点击填入输入框或跳转源材料（**不自动发送**，遵守 Spec 0027） | **导出与钉入画布时自动剥离** |

### 5.2 安全数学表达式求值器（Safe Math Evaluator）

为支撑 `ui:formula` 和 `ui:plot` 在无 WebView、零 JS 执行下流畅交互，客户端在 `app/lib/widgets/ui_fabric/math_eval.dart` 内置纯 Dart 递归下降解析器：

- 支持四则运算、幂次 `^`、一元负号、括号。
- 支持白名单常量：`pi`、`e`。
- 支持白名单数学函数：`sin`、`cos`、`tan`、`asin`、`acos`、`atan`、`sinh`、`cosh`、`tanh`、`exp`、`ln`、`log`、`sqrt`、`abs`、`floor`、`ceil`、`min`、`max`、`clamp`。
- 护栏上限：表达式长度 ≤ 256 字符、AST 深度 ≤ 16、单曲线采样点 ≤ 240、除零或 `NaN`/`Infinity` 自动断点跳过不崩溃。

---

## 6. 侧栏与画布的差异化产品设计

侧栏对话区与学习画布承载不同的学习心智。UI Fabric 层通过 `UiFabricContext` 注入渲染上下文，使同一份 Markdown 源码在两个界面下呈现恰当的形态与交互。

### 6.1 双界面行为对照矩阵

| 对比项 | 侧栏抽屉 (`study_drawer_view.dart`) & 全局助手 (`assistant_panel.dart`) | 学习画布卡片 (`study_canvas_cards.dart` + `study_markdown_reader.dart`) | 全屏精读器 (`MarkdownFocusReader` / `md_reader.dart`) |
|---|---|---|---|
| **核心定位** | **流式探索与互动实验台**（边聊边试） | **空间持久知识纸面**（可排布、可手写、可连线） | **沉浸式精读工作台**（宽屏大视野） |
| **容器宽度** | 340–680 dp 窄单栏（手机全宽） | 卡片自由宽高 + 0.05×–8× 世界缩放 + `content_scale` | 居中最大 760–960 dp 宽栏 |
| **流式渲染** | 完整支持（`closed == false` 逐行渐进绘制） | 静态为主（已固化内容，编辑保存后即时重渲染） | 静态阅读（支持分节懒加载） |
| **交互命中规则** | 始终响应触摸与鼠标；不干扰文本 `SelectionArea` 复制 | **笔墨优先**：选择工具下，非缩放、非快照时可用手指或鼠标交互；`pen` / `eraser` / `pan` / `region` 全部 `IgnorePointer` | 始终响应触摸与鼠标；兼容划词注释与旁问 |
| **交互状态存储** | 会话级内存缓存（`UiFabricSessionStore`，切页不丢，重启重置） | **持久化至 `StudyCard.responses`**（键格式 `_ui.<hash>.<key>`），**绝不修改 `card.text`**，随画布保存与同步 | 有来源卡时共享其 `responses`，独立阅读时使用文档内存 |
| **视觉表面规范** | 遵循 M3 tonal surface（`surfaceContainerHigh`），严禁嵌套 `GlassSurface` | 遵循 `StudyChrome.paper` 纸张色调，随深浅色同步，阴影克制 | 遵循文档阅读器浅/深色调 |
| **允许组件范围** | 全部 Tier 0 + Tier 1（含 `ui:actions`）+ Tier 2 | 全部 Tier 0 + Tier 1（**自动隐藏 `ui:actions`**）+ Tier 2 | 全部 Tier 0 + Tier 1（`ui:plot`/`ui:compare` 自动展开宽布局） |
| **缩放 LOD 策略** | 无缩放问题，窄屏下宽表自动转卡片或横向滚动 | 当 `camera.zoom * card.contentScale < 0.45` 时，复杂 `ui:plot` / `ui:flow` 切为轻量静态摘要占位，保障平移缩放流畅 | 无缩放问题 |
| **特色操作** | 抽屉可钉入已完成的教学块 | 从步骤或单块套索选区发起追问 | 阅读、查看原文、划词旁注 |

### 6.2 从抽屉保留内容

[抽屉操作](../app/lib/features/study_canvas/study_drawer_actions.dart)支持整条回答和单个教学块。「贴到画布」保留整条回答。需要分成多卡的草稿仍须预览。直接生成卡片时，`studyCanvasAnswer` 移除证据标记、建议标记和 `ui:actions`，其他教学块保留 Markdown 原文。

「钉到画布」提取一个已闭合的教学块。标题优先使用块标题，缺省时取问题。新卡继承来源和已保存的交互值。同一会话、轮次和块哈希再次钉入时会定位到原卡。新建只占一次撤销，保存后上报 `answer_pasted`。

### 6.3 画布手写、划词与撤销的兼容性保障

- **划词锚点零破坏**：[study_markdown_reader.dart](../app/lib/features/study_canvas/study_markdown_reader.dart) 的划词批注重定位依赖 `card.text` 的精确 UTF-16 偏移。因为所有 UI Fabric 交互态都存在 `card.responses` 而不回写 `card.text`，用户在正文上做的黄色批注、虚线旁问和原文定位不会因点击交互控件而失效。
- **手写笔穿透**：当画布工具为 `StudyTool.pen` 或 `StudyTool.eraser`，或在卡片上识别到 `PointerDeviceKind.stylus` 时，UI Fabric 外层包装与 `_cardBody` 一致的指针门控，笔迹落在上层 ink 图层，可直接在 `ui:steps` 或 `ui:plot` 上圈画演算。
- **画布卡片文本编辑**：点击卡片「编辑 Markdown」时，直接编辑原始 Markdown 源码，用户可手动微调 `ui:plot` 公式或 `ui:steps` 步骤，保存后即刻生效。

---

## 7. 提示与上下文

[提示策略](../agent/src/ui-fabric.mjs)由助手和画布共享。普通问题只用 Markdown。推导、对比、绘图、公式、翻卡和快测可触发一到两个三行示例。单轮最多建议两个教学块。正式测验由工具生成，回复中避免重复快测。开启「偏好简洁纯文本回复」后仅提示使用普通 Markdown。后台任务不注入这组提示。

[画布会话](../agent/src/canvas-agent.mjs)回放时保留最近两轮的完整教学块，更早的块先压缩为单行摘要，再应用单条字符上限和总字节预算。引文检查跳过普通代码围栏，保留教学块正文。只有本轮签发的证据编号才能用于引用和打开来源。

---

## 8. 降级、导出与安全边界

### 8.1 确定性 Markdown 降级（`daemon/internal/portable/portable.go`）

[导出转换器](../daemon/internal/portable/portable.go)先处理教学块，再重写内部链接和时间戳。

- 遇到普通代码围栏（如 `python`）继续原样保留。
- 遇到 `ui:<kind>` 围栏块时，按[降级实现](../daemon/internal/portable/ui_fallback.go)转换。
  - `ui:steps` → 三级标题和标准有序列表
  - `ui:formula` / `ui:plot` → 三级标题、块级 LaTeX 公式和参数说明列表
  - `ui:check` → 题目 + 选项列表 + 引用块答案解析
  - `ui:cards` / `ui:compare` → 标准 GFM 表格
  - `ui:flow` → 箭头清单或 Mermaid 兼容块（可选开关，Obsidian 导出可转为 `mermaid` 围栏块，Notion 导出转为有序列表）
  - `ui:actions` / `ui:ref` → 导出时省略（或转为带标题的普通文字说明）
- **效果**：导出至 Obsidian（[spec 0012](specs/0012-obsidian-export.md)）、Notion（[spec 0013](specs/0013-notion-sync.md)）、选区导出 Markdown（[study_export.dart](../app/lib/features/study_canvas/study_export.dart)）及系统剪贴板复制时，全部得到干净可读的标准 Markdown。

### 8.2 安全与资源上限

| 风险点 | 强制约束与防御措施 |
|---|---|
| 恶意代码注入 / XSS | 零 HTML 渲染、零 JS `eval`、零动态 Dart 代码；所有组件由 Flutter 原生白名单渲染；数学求值器仅支持白名单纯函数。 |
| Prompt 注入诱导执行写操作 | `ui:actions` 仅支持 `ask`（填入输入框，不自动发送）和 `seek`/`open_source`（只读跳转）；所有写画布/删文件仍走现有 `operate.mjs` 与审批弹窗。 |
| 超大或畸形输出导致卡顿/OOM | 围栏首行信息与正文分别限 **4 KiB**，正文最多 **64 行**；单条消息最多解析 **4 个** `ui:*` 块，超出部分静默退化为折叠代码块；每条曲线的采样点 ≤ 240；表达式 AST 深度 ≤ 16。 |
| 外部追踪与隐私泄露 | 组件内图片遵循 `allowRemoteImages: false`；外部链接仅允许 `http/https/mailto` 且经系统外链提示打开。 |
| 旧版客户端兼容 | 未支持某新 `<kind>` 时，不报错，显示带标题的柔和卡片并可展开查看人类可读的原文本。 |

---

## 9. 实现入口

| 职责 | 实现 |
|---|---|
| Markdown 原文、分节与流式渲染 | [共享入口](../app/lib/widgets/coursive_markdown.dart)、[扫描器](../app/lib/widgets/ui_fabric/fabric_parser.dart)、[文档分节](../app/lib/widgets/md_reader.dart) |
| 原生组件与宿主能力 | [组件目录](../app/lib/widgets/ui_fabric/fabric_registry.dart)、[界面策略](../app/lib/widgets/ui_fabric/fabric_context.dart)、[插件渲染](../app/lib/features/plugins/declarative_renderer.dart) |
| 画布卡片与引用 | [画布桥接](../app/lib/features/study_canvas/study_ui_fabric_bridge.dart)、[来源与复制](../app/lib/features/study_canvas/study_citations.dart)、[卡片校验](../daemon/internal/canvas/study_context.go) |
| 助手与画布提案 | [助手宿主](../agent/src/host.mjs)、[画布宿主](../agent/src/canvas-agent.mjs)、[提案校验](../agent/src/canvas-workspace.mjs) |
| 导出 | [客户端](../app/lib/widgets/ui_fabric/fabric_fallback.dart)、[守护进程](../daemon/internal/portable/ui_fallback.go)、[共享样例](specs/fixtures/ui-fabric/cases.json)、[资料库说明](../daemon/internal/courses/readme.go) |

---

## 10. 作用域划分与 GitHub 跟踪路线图

全部工作已通过 [Epic #173](https://github.com/WALKERKILLER/Coursive/issues/173) 及其 8 个 Sub-issue（附 `Blocked by` 依赖关系）跟踪：

| Sub-issue | 阶段 | 作用域 | 核心交付 | 前置依赖 |
|---|---|---|---|---|
| [UF-01 #174](https://github.com/WALKERKILLER/Coursive/issues/174) | Phase 0 | `docs` | 两份编号 Spec、确认 MADR 0125、建立跨端共享 `docs/specs/fixtures/ui-fabric/cases.json` | 无 |
| [UF-02 #175](https://github.com/WALKERKILLER/Coursive/issues/175) | Phase 1 | `app` | `ui_fabric/` 流式解析器、限额护栏、`UiFabricContext`、`UiFabricStateStore` 与 Tier 0 标准 Markdown 升格 | `#174` |
| [UF-03 #176](https://github.com/WALKERKILLER/Coursive/issues/176) | Phase 1 | `app` | 首批 4 个核心组件（`ui:steps`、`ui:check`、`ui:compare`、`ui:actions`）与侧栏/全局助手接线 | `#175` |
| [UF-04 #177](https://github.com/WALKERKILLER/Coursive/issues/177) | Phase 1 | `agent` | `ui-fabric.mjs` 低 Token Prompt 路由、多轮历史压缩、`invalidQuotations` 引文核验穿透 | `#174` |
| [UF-05 #178](https://github.com/WALKERKILLER/Coursive/issues/178) | Phase 2 | `app` / `daemon` | 画布卡片/旁问/精读接线、笔墨优先、缩放 LOD、`StudyCard.responses` 持久化与单块「钉到画布」 | `#176` |
| [UF-06 #179](https://github.com/WALKERKILLER/Coursive/issues/179) | Phase 3 | `app` | 纯 Dart 安全数学求值器 `math_eval.dart`、`ui:formula` 与 `ui:plot` | `#175` |
| [UF-07 #180](https://github.com/WALKERKILLER/Coursive/issues/180) | Phase 3 | `app` / `plugin-contract` | `ui:cards`、`ui:flow`、Tier 2 `ui:ref` 绑定与补齐 Spec 0032 `DeclarativeRenderer` 占位节点 | `#176`、`#179` |
| [UF-08 #181](https://github.com/WALKERKILLER/Coursive/issues/181) | Phase 3 | `daemon` / `app` / `docs` | `portable/ui_fallback.go` 确定性纯 Markdown 降级、文档更新与全量门禁验收 | `#174`、`#178`、`#180` |

---

## 11. 验收指标与风险缓解

### 11.1 产品与工程验收目标

以下是评测目标。提示词长度取决于分词器，输出节省比例取决于对照格式。模型容错率、首帧延迟和掉帧率需分别用模型样本和目标设备测量。

- **Token 效率**：对比等价 JSON 方案，8 类组件平均输出结构 Token 降低 **≥ 60%**；普通纯问答轮次额外 Prompt 消耗 **≤ 280 tokens**，输出 0 额外 Token。
- **首帧流式延迟**：`ui:*` 围栏块首个有效行到达后 **≤ 50 ms** 渲染出组件骨架，无闭合前整块闪烁或高度剧烈跳动。
- **解析鲁棒性**：面对轻量模型常见格式瑕疵（中文冒号、多余缩进、漏写闭合围栏），解析成功率 **≥ 98%**，失败退化为可读文本块 0 崩溃。
- **画布性能**：包含 10 张带 `ui:plot`/`ui:steps` 卡片的画布，在桌面与平板平移缩放时掉帧率不高于纯文本卡片基线 5%。
- **导出保真度**：Obsidian、Notion 与纯 Markdown 导出对 8 类组件的降级覆盖率 **100%**。

### 11.2 关键风险与对策

| 风险 | 影响 | 缓解策略 |
|---|---|---|
| 模型滥用 UI 块导致“花哨过度”、干扰严肃阅读 | 阅读体验碎片化，Token 反而上升 | 提示词限制生成数量（单轮 ≤ 2 块，简单问答禁用）；提供设置项「偏好简洁纯文本回复」让用户随时降级为仅 Tier 0。 |
| `gpt_markdown` 在流式刷新时频繁重建有状态子 Widget，导致用户刚拖动的滑块或勾选状态重置 | 交互状态丢失、体验割裂 | 所有状态抽离出 Widget 树，按 `(scopeId, blockHash, key)` 托管在外部 `UiFabricStateStore`（侧栏内存态 / 画布 `card.responses`），Widget 仅为无状态或薄壳视图。 |
| 复杂数学表达式导致绘制异常或极值爆炸 | 图像空白或坐标轴失真 | `math_eval.dart` 隔离 `NaN`/`Infinity`，自动采用分位数裁剪（P5–P95）计算默认 Y 轴范围，并允许用户手动重置视图。 |
| 用户在画布上修改了 `card.text` 中的 `ui:*` 内容，导致旧 `responses` 键残留 | 冗余数据缓慢累积 | 卡片保存时按当前文本中存在的 `ui:*` 块哈希清理孤立的 `_ui.*` 键，保持 `StudyDocument` 精简。 |

import { Type } from "typebox";
import { skillGroups } from "./builtin-skills.mjs";
import { QUIZ_PLAYBOOK } from "./practice.mjs";

// ---- groups for on-demand loading ----

export const CORE = ["current_context", "find_tools", "read_transcript", "search_library", "suggest_actions"];

export const GROUPS = {
	course: { label: "课程与节次", tools: ["list_courses", "list_lectures", "lecture_info"], words: "课程 节次 课次 老师 列表 哪节 日期 course lecture" },
	notes: {
		label: "笔记",
		tools: ["list_notes", "read_note", "save_note", "lecture_info", "read_timeline"],
		with: ["materials"],
		words: "笔记 整理 保存 总结 复习 讲义 知识点 note",
	},
	schedule: { label: "日程", tools: ["mark_schedule", "list_schedule", "update_schedule"], words: "日程 作业 考试 截止 ddl 活动 提醒 日历 安排 交 schedule homework exam deadline" },
	outline: { label: "时间轴大纲", tools: ["read_timeline", "generate_timeline", "save_timeline"], words: "大纲 时间轴 时间线 章节 目录 结构 outline timeline chapter" },
	materials: {
		label: "PPT 与课件",
		tools: ["view_slides", "list_courseware", "search_courseware", "read_courseware", "view_images"],
		words: "ppt 幻灯片 截图 板书 图片 看图 课件 讲义 pdf 教材 资料 文档 courseware slides image",
	},
	practice: {
		label: "练习题",
		tools: ["create_quiz", "list_quizzes", "read_quiz_results", "lecture_info"],
		with: ["materials"],
		words: "出题 练习 测验 自测 题目 选择题 考考 刷题 错题 quiz test practice",
	},
	help: { label: "应用帮助", tools: ["app_guide"], words: "怎么 如何 功能 设置 帮助 使用 下载 登录 转写 模型 help" },
};

function indexTerms(groups) {
	return Object.entries(groups).map(([id, group]) => ({
		id,
		terms: [group.label, group.words, ...group.tools].join(" ").toLowerCase().split(/\s+/),
	}));
}

function matchGroups(query, index) {
	const q = query.toLowerCase();
	const matches = [];
	for (const { id, terms } of index) {
		let score = 0;
		for (const term of terms) {
			if (term && (q.includes(term) || term.includes(q))) score++;
		}
		if (score) matches.push({ id, score });
	}
	return matches.sort((a, b) => b.score - a.score).map(match => match.id);
}

// Loaded with the notes group (via find_tools), so it costs no context until
// the assistant actually writes notes.
const NOTE_PLAYBOOK = `写课堂笔记的流程（按顺序执行）：
1. 定位：lecture_info 看时长、PPT 时间点、已有大纲/笔记；有大纲就 read_timeline，用它做骨架。
2. 先读字幕：read_transcript 从头按 from_sec 连续分页读完整节课，不能跳段（保存时会检查是否读完）。字幕是笔记的主体依据；已有的笔记最多作参考，不要照搬。边读边记两类位置（带时间）：
   - 重点：定义、定理/公式/推导步骤、方法流程、例题、老师强调（“重点”“要考”“注意”“记住”）、课堂问答、作业与考试安排；
   - 疑点：可能识别错的术语/人名/符号、口述的公式（“dp 等于 rho 乘…”）、指着画面说的话（“看这里”“这个图”“如图”）、含糊或前后矛盾处。
3. 对照 PPT：view_slides 一次传入多个重点/疑点时间（每次 ≤6 个），看当时的 PPT，校正术语、符号、公式、图表。PPT 与字幕冲突时以 PPT 为准；PPT 也看不清的保留疑问。
4. 查课件：list_courseware 有已解析的课件时，用 search_courseware 按关键词（概念名、公式名、例题名）查相关段落，必要时 read_courseware 读上下文、view_images 看插图，补全推导和准确表述。没有课件就跳过。
5. 写作并保存：save_note 新建一篇（务必带 lecture_id 和 course_id，不要传 note_id；只有用户明确要求改写某篇时才覆盖），然后在回复里用两三句话说明覆盖了什么、哪些地方存疑，不要把整篇笔记贴进聊天。

写作要求（适用于各类课程）：
- 只写知识内容，不写“本笔记根据字幕整理”“从 PPT 可以看到”之类的过程描述。
- 先判断课程类型再组织：
  · 理工推导：概念 → 公式/定理 → 推导关键步骤 → 适用条件与物理/几何意义 → 例题与解法；
  · 文史社科：核心论点 → 论据与案例 → 不同观点比较 → 时间线/人物/概念关系；
  · 语言、编程、实验：规则或语法 → 代码/操作步骤（代码块）→ 常见错误 → 练习；
  · 研讨、答疑：问题 → 各方观点 → 老师总结。
- 结构：标题从 ### 开始。有作业/考试/签到/分组安排时，开头写“### 课程提醒”（带明确日期的同时用 mark_schedule 标记）。正文按大纲章节或课堂阶段展开，每个阶段都要覆盖，课堂问答和例题不能漏。结尾写“### 小结”（3–6 条）和“### 自测题”（3–5 道，附简要答案）。
- 详细程度：不看录像也能学懂，每 10 分钟课程大约 300–600 字；推导写出关键中间步骤，不只给结论。
- 每个要点后附时间戳 [mm:ss]。信息量大的 PPT（公式页、图表页、总结页，一般 2–6 张）用 view_slides 给出的写法嵌入；引用课件用 search_courseware 给出的链接。
- 公式一律 LaTeX：行内 $...$，独立公式 $$...$$ 单独成行；公式里不写中文，需要时用 \\text{}。
- 字幕、PPT、课件都无法确认的内容，用“> ⚠️ 存疑：……”单独标出，不要编造。`;

// Each conversation owns a fixed catalog. Build its search index only if a
// query arrives, and remember the displayed first sentence of each tool.
export function discoveryTool(conv, pluginGroups, extraGroups, tools) {
	const own = { ...GROUPS, ...extraGroups };
	const all = { ...own, ...pluginGroups, ...(conv.kind === "task" ? {} : skillGroups) };
	const plugins = Object.entries(pluginGroups);
	const text = (value, details = {}) => ({ content: [{ type: "text", text: value }], details });
	let index;
	const summaries = new Map();
	function summary(name) {
		if (!summaries.has(name)) {
			const description = tools.find(tool => tool.name === name)?.description
				?? plugins.find(([, group]) => Object.hasOwn(group.descriptions ?? {}, name))?.[1].descriptions[name]
				?? "";
			summaries.set(name, description.split(/(?<=\.)\s/, 1)[0]);
		}
		return summaries.get(name);
	}
	return {
		name: "find_tools",
		label: "加载工具",
		description:
			"Load more tools before using them. Groups: " +
			Object.entries(own)
				.map(([id, g]) => `${id} (${g.label}: ${g.tools.join(", ")})`)
				.join("; ") +
			(plugins.length ? `. Plugin groups: ${plugins.map(([id, g]) => `${id} (${g.label})`).join("; ")}` : "") +
			". Pass groups directly when you know them, or a query in the user's words. Loaded tools are callable from your next step.",
		promptSnippet: `find_tools(groups|query): load tool groups (${Object.keys(own).join(", ")})`,
		parameters: Type.Object({
			groups: Type.Optional(Type.Array(Type.Union(Object.keys(all).map((k) => Type.Literal(k))))),
			query: Type.Optional(Type.String({ description: "What you need to do, e.g. 标记作业截止日期" })),
		}),
		execute: async (_id, { groups = [], query }) => {
			let ids = [...new Set([...groups, ...(query?.trim() ? matchGroups(query, index ??= indexTerms(all)) : [])])].filter((id) => Object.hasOwn(all, id));
			ids = [...new Set(ids.flatMap((id) => [id, ...(all[id]?.with ?? [])]))];
			if (!ids.length) return text(`没有匹配的工具组。可选：${Object.entries(all).map(([id, g]) => `${id}（${g.label}）`).join("、")}`);
			const names = [...new Set(ids.flatMap((id) => all[id].tools))];
			conv.load(names);
			const lines = names.map(n => "- " + n + ": " + summary(n));
			const playbook = [ids.includes("notes") && NOTE_PLAYBOOK, ids.includes("practice") && QUIZ_PLAYBOOK, ...ids.map((id) => all[id]?.playbook)]
				.filter(Boolean)
				.map((p) => `\n\n${p}`)
				.join("");
			return text(`已加载 ${ids.map((id) => all[id].label).join("、")}，下一步即可调用：\n${lines.join("\n")}${playbook}`, { loaded: names });
		},
	};
}

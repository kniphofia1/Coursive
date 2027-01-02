import { validateWidgetProposal, teachingPlanSchema, teachingAdvice } from "./widget-proposal.mjs";
import proposeTool from "./tool-registry/propose.json" with { type: "json" };
import { locator } from "./tool-registry/locator.mjs";
import { createHash } from "node:crypto";
import { Type } from "typebox";
import { validateFabricNote } from "./ui-fabric.mjs";
import { neutralize } from "./canvas-evidence-text.mjs";

const str = (maxLength = 120) => Type.String({ minLength: 1, maxLength });
const page = Type.Integer({ minimum: 1, maximum: 5000 });
const offset = Type.Optional(Type.Integer({ minimum: 0, maximum: 1000000 }));
const tool = (name, description, fields) => ({
	name,
	description,
	parameters: Type.Object(fields, { additionalProperties: false }),
});
const image = Type.Optional(Type.Boolean());
const evidence = Type.Array(str(16), { maxItems: 16 });
const operation = Type.Object(
	{
		op: Type.Union(
			[
				"add",
				"add_widget_card",
				"update",
				"remove",
				"connect",
				"disconnect",
				"add_quiz_card",
				"upsert_term_card",
				"link_anchor",
			].map((v) => Type.Literal(v)),
		),
		id: str(),
		source: Type.Optional(Type.Unsafe(locator)),
		target: Type.Optional(Type.Unsafe(locator)),
		relation: Type.Optional(
			Type.Union(["define", "evidence", "drill", "expand", "compare"].map((v) => Type.Literal(v))),
		),
		preview: Type.Optional(str(300)),
		scope: Type.Optional(str(100)),
		slug: Type.Optional(str(100)),
		layout: Type.Optional(Type.Unsafe(proposeTool.inputSchema.properties.operations.items.properties.layout)),
		teaching_plan: Type.Optional(Type.Unsafe(teachingPlanSchema)),
		title: Type.Optional(str(240)),
		text: Type.Optional(str(262144)),
		layer: Type.Optional(str()),
		x: Type.Optional(Type.Number()),
		y: Type.Optional(Type.Number()),
		from: Type.Optional(str()),
		to: Type.Optional(str()),
		format: Type.Optional(str(20)),
		quiz_id: Type.Optional(str()),
		evidence_ids: Type.Optional(evidence),
		sources: Type.Optional(Type.Array(str(256), { maxItems: 16 })),
	},
	{ additionalProperties: false },
);
const question = Type.Object(
	{
		stem: str(1500),
		kind: Type.Optional(Type.Union(["single_choice", "short_answer", "flashcard"].map((v) => Type.Literal(v)))),
		reference_points: Type.Optional(Type.Array(str(240), { minItems: 1, maxItems: 12 })),
		answer: Type.Optional(Type.Integer({ minimum: 0, maximum: 5 })),
		evidence_id: str(16),
		options: Type.Optional(
			Type.Array(Type.Object({ text: str(500), rationale: str(800) }), { minItems: 2, maxItems: 6 }),
		),
	},
	{ additionalProperties: false },
);

const reads = [
	tool("list_workspace_materials", "分页列出当前素材目录或检索关联课次与课件。目录可用 path 继续打开。", {
		path: Type.Optional(str(4096)),
		query: Type.Optional(str()),
		offset,
	}),
	tool("read_lesson_transcript", "读取当前画布关联课次的一分钟转写。offset 是起始毫秒。", {
		lecture_id: str(),
		offset,
	}),
	tool("list_canvas_cards", "分页检索当前画布可见卡片、页码、位置、连线与手写区域。", {
		query: Type.Optional(str()),
		offset,
	}),
	tool(
		"read_canvas_card",
		"读取可见卡片或指定 PDF 页，默认当前页。文字稀疏会自动看原图，图表题可指定 include_image。",
		{ card_id: str(), page: Type.Optional(page), offset, include_image: image },
	),
	tool("list_material_pages", "列出本画布素材目录内原件的页码。", {
		path: str(4096),
		lecture_id: Type.Optional(str()),
		offset,
	}),
	tool("read_material_page", "直接读取素材 PDF 或幻灯片原件一页，图表题可指定看图。", {
		path: str(4096),
		lecture_id: Type.Optional(str()),
		page,
		include_image: image,
	}),
	tool("list_canvas_annotations", "读取可见高光、旁注和原文锚点。", {
		card_id: Type.Optional(str()),
		offset,
	}),
];
const inkTool = tool("inspect_canvas_view", "学生明确问手写、圈画或附上裁剪选区时，按需查看相关卡片或区域。", {
	card_id: Type.Optional(str()),
	region: Type.Optional(Type.Array(Type.Number(), { minItems: 4, maxItems: 4 })),
});
const editTool = tool(
	"propose",
	"仅当用户要求制作演示、图卡、架构图或整理成卡片时，调用 propose 提交待审草稿。多框图、中英混排、架构图、状态表和流程图优先用 format 为 html，用 CSS Grid 或 Flexbox 让文字换行撑高，局部内联 SVG 只画箭头或连线，避免按字符数手算文本框。纯矢量图可用 svg，预留边距。add_widget_card 的 format 为 html 或 svg，text 为离线源码。以清单中的卡片标识为修改目标。新增卡片可用短标识，优先用 layout 指定 mode（grid 网格、flow 横向、vertical 纵向、compare 左右对照、workbench 教学工作台），同组共享 anchor、side、section，工作台用 role 标出 main、notes、sandbox、quiz。由画布按实测尺寸自动避让。引用填本轮读取的 evidence_ids。" +
		teachingAdvice,
	{
		title: str(160),
		stage_only: Type.Optional(Type.Boolean()),
		operations: Type.Array(operation, { minItems: 1, maxItems: 60 }),
	},
);
const quizTool = tool(
	"create_canvas_quiz",
	"仅当学生明确要求创建练习或测验时使用，每题引用本轮读取的原件。要求放到画布时用返回的 quiz_id 提交 add_quiz_card。",
	{ title: str(80), questions: Type.Array(question, { minItems: 1, maxItems: 30 }) },
);
const textResult = (value) => ({ content: [{ type: "text", text: neutralize(JSON.stringify(value)) }] });

const suppressInk =
	/(?:不要|不用|别|无需|忽略|不看|without|ignore|do not|don\x27t).{0,18}(?:手写|笔迹|字迹|草稿|我的算式|我写|我画|圈画|圈出|画的|批注|handwrit|my (?:working|diagram|annotation))/iu;
const mentionsInk =
	/(?:手写|笔迹|我写|我画|我圈出|我的(?:字迹|草稿|算式)|圈画|批注|handwrit|my (?:working|diagram|annotation))/iu;
const generalInkQuestion =
	/(?:手写|圈画|笔迹|字迹|草稿|handwriting).{0,4}(?:识别原理|是什么|的定义|recognition works)/iu;

function explicitQuizRequest(text) {
	const english =
		/\b(?:create|make|generate|add)\s+(?:a\s+)?(?:(?:practice\s+)?quiz|(?:\d+\s+)?practice\s+questions?)\b/iu.exec(
			text,
		);
	if (english)
		return /(?:^|[.,!?:])\s*(?:(?:can|could|would|will) you\s+)?(?:please\s+)?$/iu.test(text.slice(0, english.index));
	if (/不(?:要|用|必|需要|想)|无需|别|勿|怎么|如何/u.test(text)) return false;
	const request =
		/(?:出|做|生成|创建|来|添加|设计)\s*(?:[一二三四五六七八九十两几\d]+\s*[道个套份组场些][^，。！？,!?\n]{0,8}|[个些])?\s*(?:练习题|测验|小测|选择题|quiz\b|practice questions?\b)(?!的?(?:答案|解法|解析))/iu.exec(
			text,
		);
	if (!request) return false;
	// A verb inside a word like 指出 or 接下来 isn't a request to create anything.
	return /(?:^|[，。！？,!?\s]|请|麻烦|帮忙|给我|帮我|为我|(?:根据|基于|按|针对|结合|围绕|用).{1,20})$/u.test(
		text.slice(0, request.index),
	);
}

export function workspaceIntent(
	text,
	/** @type {{
	 * skill?: string, intent?: string, proposal_grant?: boolean, quiz_grant?: boolean,
	 * chips?: {kind: string, attachment_id?: string}[], shortcut?: {scope: string, promptTemplate?: string}
	 * }} */
	{ skill, intent, proposal_grant, quiz_grant, chips, shortcut } = {},
) {
	const answerOnly =
		skill === "socratic" ||
		/只(?:需|要)?(?:回答|讲解|解释|问答)|(?:不|别|勿|无需|不用|不要).{0,6}(?:建卡|制卡|创建卡|[改动]画布|生成.{0,2}卡|添加.{0,2}卡)|answer only|(?:do not|don't|no) (?:create |add )?(?:any )?cards?/iu.test(
			text,
		);
	const quiz =
		!answerOnly &&
		!skill &&
		intent !== "widget" &&
		!shortcut &&
		(quiz_grant === true || (proposal_grant === true && explicitQuizRequest(text)));
	const edit = !answerOnly && (proposal_grant === true || skill === "handout" || quiz);
	const ink =
		!suppressInk.test(text) &&
		!suppressInk.test(shortcut?.promptTemplate ?? "") &&
		(shortcut?.scope === "ink" ||
			chips?.some((c) => c?.kind === "region" && typeof c.attachment_id === "string" && c.attachment_id.length > 0) ||
			(mentionsInk.test(text) && !generalInkQuestion.test(text)));
	return { quiz, edit, ink };
}

const summaries = {
	list_canvas_cards: "检索画布卡片",
	list_workspace_materials: "查找学习素材",
	read_lesson_transcript: "查阅课堂转写",
	list_canvas_annotations: "查阅画布批注",
	inspect_canvas_view: "查看手写与圈画",
	propose: "整理画布卡片",
	create_canvas_quiz: "制作练习题",
	search_course_materials: "检索课程资料",
	find_classroom_passage: "查找课堂讲解",
	get_video_context: "读取课程转写",
	inspect_canvas_region: "查看选区画面",
	get_canvas_context: "查看当前选区",
	read_material_passage: "阅读素材原文",
	list_material_pages: "查看原件页码",
};
export function activitySummary(name, args, cards = []) {
	if (name === "read_canvas_card" || name === "read_material_page") {
		const card = cards.find((c) => c.id === args.card_id);
		const title = card?.title || args.path?.split("/").at(-1);
		const p = args.page || card?.page;
		return "阅读" + (title ? "「" + String(title).slice(0, 64) + "」" : "卡片") + (p ? "第 " + p + " 页" : "");
	}
	if (name === "search_course_materials" && args.query)
		return "检索课程资料「" + String(args.query).slice(0, 36) + "」";
	return summaries[name] || "查阅学习资料";
}

function transcriptLink(anchor) {
	if (anchor.kind !== "video" || !anchor.source_lecture_id) return {};
	const query = new URLSearchParams({
		v: "1",
		t: String(Math.floor((anchor.time_start_ms ?? 0) / 1000)),
		start_ms: String(anchor.time_start_ms ?? 0),
		end_ms: String(anchor.time_end_ms ?? 0),
	});
	return { teaching_ref: "coursive://lecture/" + encodeURIComponent(anchor.source_lecture_id) + "?" + query };
}

export class CanvasWorkspace {
	constructor(drawer, request, view, context, observe, call) {
		this.drawer = drawer;
		this.view = view;
		this.revision = context.revision;
		this.observe = observe;
		this.hostCall = call;
		this.policy = workspaceIntent(request.question, request.drawer);
		this.skill = request.drawer.skill;
		this.widgetOnly = request.drawer.intent === "widget" && this.skill !== "handout";
		const ambient = request.drawer.ambient_focus;
		this.focusId =
			request.drawer.chips?.findLast((c) => c.object_id && c.id !== ambient?.id)?.object_id ?? ambient?.object_id;
		this.visuals = request.drawer.allow_visuals !== false;
		this.viewport = request.drawer.viewport;
		this.query = new URLSearchParams({
			session: request.conversation_id,
			turn: request.turn_id,
			run: view.id,
			visuals: this.visuals ? "1" : "0",
			ink: this.policy.ink ? "1" : "0",
			edit: this.policy.edit ? "1" : "0",
			quiz: this.policy.quiz ? "1" : "0",
			handout: this.skill === "handout" ? "1" : "0",
			widget: this.widgetOnly ? "1" : "0",
			auto_apply: !this.widgetOnly && !this.skill && request.drawer.auto_apply === true ? "1" : "0",
		});
		this.tools = [
			...reads,
			...(this.policy.ink ? [inkTool] : []),
			...(this.policy.edit ? [editTool] : []),
			...(this.policy.quiz ? [quizTool] : []),
		];
		this.cards = [...drawer.manifest.cards];
		this.tokens = new Map();
		view.source_coordinates = [];
		view.activities = [];
	}
	call(name, args) {
		return this.hostCall("POST", this.drawer.base + "/workspace/" + name + "?" + this.query, args);
	}
	token(id) {
		const t = this.tokens.get(id);
		if (!t) throw new Error("请重新读取引用的原件");
		return t;
	}
	remember(s) {
		const c = {
			label: s.label,
			card_id: s.anchor.objectId,
			path: s.anchor.original_path,
			lecture_id: s.anchor.source_lecture_id,
			page: s.anchor.page,
		};
		if (!this.view.source_coordinates.some((v) => v.card_id === c.card_id && v.path === c.path && v.page === c.page))
			this.view.source_coordinates.push(c);
	}
	async execute(name, args, scope, signal) {
		if (name === "propose") return this.propose(args);
		if (name === "create_canvas_quiz") {
			const result = await this.call(name, {
				title: args.title,
				questions: args.questions.map(({ evidence_id, ...q }) => ({
					...q,
					source_token: this.token(evidence_id),
				})),
			});
			this.view.quiz = result;
			return textResult(result);
		}
		if (name === "inspect_canvas_view") {
			if (!this.visuals) return this.blocked("enable_visuals");
			const r = await this.call(name, args.card_id || args.region ? args : { region: this.viewport });
			return this.image(r, "画布手写区域", signal);
		}
		if (name === "list_canvas_cards") {
			const result = await this.call(name, args);
			this.cards.push(...result.cards);
			return textResult(result);
		}
		if (name.startsWith("list_")) {
			const attached = this.drawer.chips.find((c) => c.kind === "courseware" && c.path === args.path);
			return textResult(
				await this.call(
					name,
					attached && name === "list_material_pages"
						? { ...args, lecture_id: args.lecture_id ?? attached.object_id }
						: args,
				),
			);
		}
		if (name === "read_material_passage" || name === "read_lesson_transcript") {
			const r = await this.call(name, args),
				s = r.source;
			if (!s?.anchor || !r.source_token) throw new Error("没有可核实的来源");
			if (name === "read_material_passage") s.id = "file-" + s.id;
			else
				s.label =
					this.drawer.chips.find((c) => c.kind === "lesson" && c.object_id === args.lecture_id)?.label || "课堂转写";
			scope.texts.set(s.id, s.text);
			this.remember(s);
			const id = scope.issue(
				s,
				name === "read_material_passage" ? "exact_text" : "timestamped_transcript",
				s.anchor,
				transcriptLink(s.anchor),
			);
			this.tokens.set(id, r.source_token);
			return textResult({ evidence_id: id, text: s.text, next_offset: r.next_offset });
		}
		const original = this.drawer.chips.find((c) => c.kind === "courseware" && c.path === args.path);
		const r = await this.call(
			name,
			name === "read_canvas_card"
				? { ...args, revision: this.revision }
				: { ...args, lecture_id: args.lecture_id ?? original?.object_id },
		);
		const s = r.source;
		if (!s?.anchor || !r.source_token) throw new Error("原件读取失败");
		if (name === "read_canvas_card" && Number.isSafeInteger(r.revision))
			this.revision = Math.max(this.revision, r.revision);
		if (scope.sources.get(s.id)?.anchor?.page === s.anchor.page) scope.seen.add(s.id);
		this.remember(s);
		// Keep quote checks scoped to the page and original text actually read.
		s.id =
			"read-" +
			createHash("sha256")
				.update(JSON.stringify([s.id, s.anchor.page, s.anchor.fingerprint]))
				.digest("hex")
				.slice(0, 32);
		const chunk = s.text ?? "";
		scope.texts.set(s.id, (scope.texts.get(s.id) ?? "") + chunk);
		const passages =
			s.kind === "video" && s.text?.trim()
				? [
						{
							evidence_id: scope.issue(s, "timestamped_transcript", s.anchor, transcriptLink(s.anchor)),
							text: neutralize(s.text),
						},
					]
				: scope.passages(s, s.anchor.start ? 0 : (args.offset ?? 0));
		for (const p of passages) if (p.evidence_id) this.tokens.set(p.evidence_id, r.source_token);
		const result = textResult({
			label: s.label,
			page: s.anchor.page,
			passages,
			next_offset: s.next_text_offset,
		});
		if (r.data && this.visuals) {
			const visual = await this.image(r, s.label, signal);
			if (visual.mode !== "unavailable") {
				const id = scope.issue(s, "visual_observation", { ...s.anchor, quote: "" });
				this.tokens.set(id, r.source_token);
				result.content.push({ type: "text", text: JSON.stringify({ evidence_id: id, page: s.anchor.page }) });
			}
			result.mode = visual.mode;
			result.content.push(...visual.content);
		} else if (!this.visuals && (r.visual_needed || args.include_image)) {
			result.mode = "unavailable";
			result.content.push(...this.blocked("enable_visuals").content);
		}
		return result;
	}
	blocked(action) {
		this.view.recovery_action = { type: action };
		return {
			mode: "unavailable",
			content: [
				{
					type: "text",
					text:
						action === "enable_visuals" ? "画布看图已关闭。开启后可重试。" : "当前模型无法看图。请选择支持看图的模型。",
				},
			],
		};
	}
	async image(r, label, signal) {
		if (typeof r.data !== "string" || r.data.length > 12 * 1024 * 1024) throw new Error("原件画面超过上限");
		const seen = await this.observe(label, { bytes: Buffer.from(r.data, "base64"), mimeType: r.mimeType }, signal);
		return seen.mode === "unavailable" ? this.blocked("configure_vision") : seen;
	}
	async propose(args) {
		if (!this.policy.edit) throw Error("本轮没有提案权限");
		if (this.view.canvas_receipt) return textResult(this.view.canvas_receipt);
		const map = await this.call("list_canvas_cards", {});
		const cards = [...map.cards];
		// The active citation may be beyond the first page. Never mix map
		// positions from different document revisions in one proposal.
		if (args.operations.some((op) => op.op === "add_widget_card")) {
			while (cards.length < map.total && cards.length < 2000) {
				const page = await this.call("list_canvas_cards", { offset: cards.length });
				if (page.base !== map.base || !page.cards.length) throw Error("画布已变化，请重新读取后提交");
				cards.push(...page.cards);
			}
		}
		const operations = args.operations.map(({ evidence_ids, ...op }) => {
			if (
				![
					"add",
					"add_widget_card",
					"update",
					"remove",
					"connect",
					"disconnect",
					"add_quiz_card",
					"upsert_term_card",
					"link_anchor",
				].includes(op.op)
			)
				throw new Error("不支持这种画布修改");
			if (
				op.sources &&
				(!Array.isArray(op.sources) || op.sources.some((token) => ![...this.tokens.values()].includes(token)))
			)
				throw Error("引用须使用本轮证据编号");
			const handout = this.skill === "handout";
			if (this.skill && !(handout && op.op === "add_widget_card") && !["add", "connect"].includes(op.op))
				throw Error("学习技能只允许添加草稿");
			if (
				handout &&
				op.op === "add" &&
				/[┌┬┐╔╦╗├┼┤└┴┘]|(?:[+][-═=]{2,}){2,}|(?:[|][^|\n]{0,16}){3,}[|]\s*\n\s*\d+\s+\d+/u.test(op.text)
			)
				throw Error("请把字符框图或甘特图改成窄列 Markdown 表格或交互图卡");
			if (handout && op.op !== "connect" && !evidence_ids?.length && !op.sources?.length)
				throw Error("请先核实每张卡片的来源");
			if (this.widgetOnly && (args.operations.length !== 1 || op.op !== "add_widget_card"))
				throw Error("本轮只能提交一张待审演示卡");
			const widget = op.op === "add_widget_card";
			if (!validateWidgetProposal(op) && op.text !== undefined) validateFabricNote(op.text, evidence_ids);
			if (evidence_ids?.length) op.sources = evidence_ids.map((id) => this.token(id));
			if (widget || op.op === "add" || op.op === "add_quiz_card" || op.op === "upsert_term_card") {
				op.layer ??= map.layers.find((l) => !l.locked)?.id;
				const focus = widget && !handout && !op.layout && cards.find((c) => c.id === this.focusId);
				op.layout = {
					origin: { x: op.x ?? this.viewport[0], y: op.y ?? this.viewport[1] },
					...(focus ? { anchor: focus.id, side: "right" } : op.layout),
				};
				delete op.x;
				delete op.y;
			}
			return op;
		});
		const result = await this.call("propose", {
			base: map.base,
			stage_only:
				this.query.get("auto_apply") !== "1" ||
				operations.some((op) => op.op === "add_widget_card" || op.op === "remove") ||
				!!this.skill ||
				args.stage_only === true,
			title: args.title,
			operations,
		});
		this.view.canvas_receipt = {
			title: args.title,
			added: operations.filter((o) => o.op.startsWith("add")).length,
			card_id: operations.find((o) => ["add", "add_widget_card", "add_quiz_card", "update"].includes(o.op))?.id,
			...result,
		};
		return textResult(this.view.canvas_receipt);
	}
}

export function historyCoordinates(turn) {
	const list = (value) => (Array.isArray(value) ? value : []);
	const bounded = (value, limit) => (typeof value === "string" ? value.slice(0, limit) : undefined);
	const rows = [
		...list(turn.chips),
		turn.ambient_focus,
		...list(turn.result?.sources),
		...list(turn.result?.source_coordinates),
	];
	const coordinates = rows
		.filter((c) => c && typeof c === "object")
		.slice(-8)
		.map((c) => ({
			label: bounded(c.label, 120),
			card_id: bounded(c.card_id || c.object_id, 120),
			path: bounded(c.path || c.original_path, 512),
			lecture_id: bounded(c.lecture_id || c.source_lecture_id, 120),
			page: Number.isInteger(c.page || c.anchor?.page) ? c.page || c.anchor.page : undefined,
		}))
		.filter((c) => c.card_id || c.path);
	return coordinates.length ? "\n[本轮曾查看] " + neutralize(JSON.stringify(coordinates)).slice(0, 1500) : "";
}

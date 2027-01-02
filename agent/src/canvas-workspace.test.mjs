import test from "node:test";
import assert from "node:assert/strict";
import { CanvasRunner, CanvasToolScope, invalidQuotations } from "./canvas-agent.mjs";
import { Catalog, familyVision } from "./catalog.mjs";
import { CanvasWorkspace, workspaceIntent } from "./canvas-workspace.mjs";

const notebook = "a".repeat(32),
	canvas = "nb:" + notebook,
	session = "drawer-worksheet";
const pdf = "电路图作业.pdf",
	card = "worksheet";
const manifest = {
	canvas_id: canvas,
	course_id: "",
	cards: [
		{ id: card, title: pdf },
		{ id: "note", title: "读书笔记" },
	],
	edges: [],
	files: [pdf],
};
const pageSource = (page, material = false) => ({
	id: material ? "material" : "object-" + card,
	label: pdf,
	kind: "pdfdoc",
	text: String(page),
	image_path: "cache/page-" + page + ".png",
	anchor: {
		id: material ? "material" : "object-" + card,
		objectId: material ? "" : card,
		original_path: material ? pdf : "",
		kind: "pdf",
		page,
		fingerprint: "hash-" + page,
	},
});
const ask = (name, args) => ({
	role: "assistant",
	stopReason: "toolUse",
	usage: {},
	content: [{ type: "toolCall", id: name, name, arguments: args }],
});
const answer = (text) => ({
	role: "assistant",
	stopReason: "stop",
	usage: {},
	content: [{ type: "text", text }],
});
const chip = { id: "focus", kind: "card", label: pdf, object_id: card };
const pictures = (p) => Buffer.from("resolved-original-page-" + p).toString("base64");

test("drawer worksheet follows a card, discovers a different page, and resumes from saved coordinates without old pixels", async () => {
	const turns = [],
		calls = [];
	let inspect,
		canSee = true,
		bridge = false;
	const runner = new CanvasRunner(
		{
			currentModel: async () => ({ id: "vision", input: canSee ? ["text", "image"] : ["text"] }),
			visionModel: async () => (bridge ? { id: "fixture-vision", provider: "test" } : null),
			runtime: {
				completeSimple: (model, input) => {
					if (model.id !== "fixture-vision") return inspect(input);
					assert(input.messages[0].content.some((v) => v.type === "image" && v.data === pictures(1)));
					return answer("图中输入 A 连接反相器。");
				},
			},
		},
		{
			bindSession: async (c, s) => assert.deepEqual([c, s], [canvas, session]),
			call: async (_method, path, body) => {
				if (path.includes("/manifest?")) return manifest;
				if (path.endsWith("/context"))
					return {
						revision: 1,
						sources: body.objects.includes(card) ? [pageSource(1)] : [],
						object_ids: body.objects,
					};
				if (path.includes("/conversations/")) return { turns };
				assert.fail(path);
			},
			workspaceCall: async (_method, path, args) => {
				const url = new URL(path, "http://localhost"),
					name = url.pathname.split("/").at(-1);
				calls.push([name, args]);
				if (name === "list_canvas_cards") return { cards: manifest.cards, total: 2 };
				const material = name === "read_material_page";
				if (material) assert.equal(args.path, pdf);
				else assert.equal(args.card_id, card);
				const p = args.page ?? 1,
					enabled = url.searchParams.get("visuals") === "1";
				return {
					source: pageSource(p, material),
					source_token: "token-" + p,
					visual_needed: true,
					...(enabled ? { data: pictures(p), mimeType: "image/png" } : {}),
				};
			},
		},
	);
	async function run(question, chips, model, extra = {}) {
		const id = "t" + (turns.length + 1),
			turn = { id, question, state: "running", chips };
		turns.push(turn);
		inspect = model;
		const job = await runner.start({
			notebook_id: canvas,
			canvas_id: canvas,
			question,
			turn_id: id,
			conversation_id: session,
			selection: { revision: 1 },
			drawer: {
				canvas_id: canvas,
				session_id: session,
				turn_id: id,
				viewport: [0, 0, 500, 500],
				chips,
				...extra,
			},
		});
		await runner.jobs.get(job.id).done;
		const result = runner.status(job.id);
		assert.equal(result.state, "done", result.error);
		Object.assign(turn, { state: "done", answer: result.answer, result });
		return result;
	}
	function cite(input, page) {
		const content = input.messages.at(-1).content;
		assert(content.some((v) => v.type === "image" && v.data === pictures(page)));
		const evidence = content
			.filter((v) => v.type === "text")
			.map((v) => {
				try {
					return JSON.parse(v.text);
				} catch {
					return {};
				}
			})
			.find((v) => v.evidence_id);
		return answer("输出取决于输入电平。 [[e:" + evidence.evidence_id + "]]");
	}
	const a = await run("为什么等于 0？", [chip], (input) => cite(input, 1));
	assert.equal(a.evidence[0].kind, "visual_observation");
	assert.equal(a.evidence[0].anchor.page, 1);
	await run("选 A 还是选 B？", [{ ...chip, kind: "passage" }], (input) => cite(input, 1));
	const noImage = (input) => {
		assert(!input.messages.at(-1).content.some((v) => v.type === "image"));
		return answer("只用文字回答。");
	};
	const note = { id: "manual", kind: "card", label: "读书笔记", object_id: "note" };
	await run("为什么等于 0？", [], noImage, { ambient_focus: chip });
	await run("怎么解？", [note], noImage, { ambient_focus: chip });
	await run("下一页怎么解？", [chip], noImage);
	await run("第 2 页选 A 还是 B？", [chip], noImage);
	const crop = { id: "crop", kind: "region", label: "算式" };
	for (const question of ["怎么解？", "忽略截图，只读文字", "Explain selection sort"]) {
		const unchecked = await run(question, [crop], noImage, { allow_visuals: false });
		assert.equal(unchecked.recovery_action, undefined, question);
		assert.equal(unchecked.answer, "只用文字回答。");
	}
	const selected = await run("框选的题怎么解？", [crop], noImage, { allow_visuals: false });
	assert.equal(selected.recovery_action.type, "enable_visuals");
	const attached = await run("怎么解？", [{ ...crop, attachment_id: "shot" }], noImage, { allow_visuals: false });
	assert.equal(attached.recovery_action.type, "enable_visuals");
	const b = await run("看看画布上那份作业 PDF 第 2 页", [], (input) => {
		assert(!JSON.stringify(input.messages).includes(pictures(1)));
		const last = input.messages.at(-1);
		if (last.role === "user") return ask("list_canvas_cards", { query: "作业" });
		if (last.toolName === "list_canvas_cards")
			return ask("read_canvas_card", { card_id: card, page: 2, include_image: true });
		return cite(input, 2);
	});
	assert.equal(b.evidence[0].anchor.objectId, card);
	assert.equal(b.source_coordinates[0].page, 2);
	const c = await run("那下一页第 3 题呢？", [], (input) => {
		if (input.messages.at(-1).role === "user") {
			assert.match(input.messages.at(-3).content[0].text, /"card_id":"worksheet".*"page":2/);
			assert(!JSON.stringify(input.messages).includes(pictures(2)));
			return ask("read_canvas_card", { card_id: card, page: 3 });
		}
		return cite(input, 3);
	});
	assert.equal(c.evidence[0].anchor.page, 3);
	const d = await run("请读这份素材的图", [{ id: "file", kind: "file", label: pdf, path: pdf }], (input) =>
		input.messages.at(-1).role === "user"
			? ask("read_material_page", { path: pdf, page: 1, include_image: true })
			: cite(input, 1),
	);
	assert.equal(d.evidence[0].anchor.original_path, pdf);
	const off = await run(
		"这页的图说明什么？",
		[],
		(input) => {
			assert(!input.messages.some((m) => m.content.some((v) => v.type === "image")));
			return answer("看图才能回答。");
		},
		{ ambient_focus: chip, allow_visuals: false },
	);
	assert.equal(off.recovery_action.type, "enable_visuals");
	assert(!off.evidence.length);
	canSee = false;
	const unavailable = await run("看看这页的图", [chip], (input) => {
		assert(!input.messages.at(-1).content.some((v) => v.type === "image"));
		return answer("需要识图模型。");
	});
	assert.equal(unavailable.recovery_action.type, "configure_vision");
	bridge = true;
	const described = await run("看这页作业图", [chip], (input) => {
		const content = input.messages.at(-1).content;
		assert(!content.some((c) => c.type === "image"));
		assert(content.some((c) => c.text?.includes("图中输入 A 连接反相器")));
		const proof = content
			.map((c) => {
				try {
					return JSON.parse(c.text);
				} catch {
					return {};
				}
			})
			.find((c) => c.evidence_id);
		return answer("A 连接反相器。 [[e:" + proof.evidence_id + "]]");
	});
	assert.equal(described.evidence[0].kind, "visual_observation");
	canSee = true;
	let page = 0;
	await run("查阅各页", [], (input) => {
		const last = input.messages.at(-1);
		if (page > 0 && page <= 6) assert(last.content.some((c) => c.type === "image" && c.data === pictures(page)));
		if (page === 7) {
			assert(last.isError && last.content.some((c) => c.text?.includes("上限")));
			return answer("本轮已查阅六页。");
		}
		return ask("read_canvas_card", { card_id: card, page: ++page, include_image: true });
	});
	assert(c.activities.every((a) => a.status === "done" && !a.summary.includes(card)));
});

test("a learner edit during a run refreshes card reads without changing the proposal base", async () => {
	const original = "initial note before the edit";
	let revision = 1,
		text = original;
	const revisions = [];
	const context = { revision, sources: [], object_ids: [] };
	const scope = new CanvasToolScope(context);
	const workspace = new CanvasWorkspace(
		{ base: "/canvas", manifest, chips: [] },
		{
			question: "add a card",
			drawer: { proposal_grant: true, viewport: [0, 0, 500, 500] },
			conversation_id: session,
			turn_id: "turn",
		},
		{ id: "run" },
		context,
		null,
		async (_method, path, args) => {
			const name = path.split("?")[0].split("/").at(-1);
			if (name === "list_canvas_cards")
				return { cards: [], ink_bounds: [], layers: [{ id: "main" }], base: "current-base" };
			if (name === "propose") {
				assert.equal(args.base, "current-base");
				throw new Error("canvas changed before staging");
			}
			assert.equal(name, "read_canvas_card");
			revisions.push(args.revision);
			return {
				revision,
				source_token: "proof-" + revision,
				source: {
					id: "note",
					kind: "text",
					label: "Note",
					text,
					anchor: { objectId: "note", fingerprint: "v" + revision },
				},
			};
		},
	);
	const read = async () =>
		JSON.parse((await workspace.execute("read_canvas_card", { card_id: "note" }, scope)).content[0].text);
	assert.equal((await read()).passages[0].text, text);
	revision++;
	text = "edited note after the learner wrote";
	const fresh = (await read()).passages[0];
	assert.equal(fresh.text, text);
	assert.deepEqual(invalidQuotations("“" + original + "”[[e:" + fresh.evidence_id + "]]", scope), [fresh.evidence_id]);
	assert.equal((await read()).passages[0].text, text);
	assert.deepEqual(revisions, [1, 1, 2]);
	await assert.rejects(
		workspace.execute("propose", { title: "Summary", operations: [{ op: "add", id: "summary" }] }, scope),
		/changed before staging/,
	);
	assert.equal(workspace.view.canvas_receipt, undefined);
});

test("catalog vision uses declared input modalities, then attachment support, then model family", async () => {
	const catalog = new Catalog(".");
	for (const input of [undefined, ["text"], ["text", "image"], []]) {
		for (const attachment of [undefined, true, false]) {
			for (const id of ["gpt-4o", "gpt-4o-audio-preview"]) {
				const model = { id, attachment, modalities: { input } };
				catalog.load = async () => ({ fixture: { models: { [id]: model } } });
				const expected = input !== undefined ? input.includes("image") : (attachment ?? id === "gpt-4o");
				assert.equal((await catalog.lookup(id, "fixture")).vision, expected, JSON.stringify(model));
			}
		}
	}
});

test("vision inference respects known model families and explicit edit requests control tools", () => {
	for (const id of [
		"gemini-2.5-pro",
		"gpt-4o-mini",
		"gpt-4.1",
		"o1",
		"o3",
		"o4-mini",
		"claude-3-sonnet",
		"claude-sonnet-4-5",
		"qwen2.5-vl",
		"qvq-max",
		"glm-4v",
		"pixtral-12b",
		"doubao-vision",
		"next-year-model-1",
		"deepseek-vl2",
	])
		assert(familyVision(id), id);
	for (const id of [
		"gpt-4o-audio-preview",
		"openai/gpt-4o-mini-audio-preview",
		"gpt-4o-realtime-preview",
		"gpt-4o-transcribe",
		"qwen-text-only",
		"gemini-embedding",
		"o1-miniature-text-only",
		"custom-text",
		"deepseek-chat",
		"gpt-3.5-turbo",
		"whisper-1",
		"bge-reranker-v2",
	])
		assert(!familyVision(id), id);
	for (const q of ["这页第1题怎么做？", "不要创建卡片，直接给我讲", "如何创建画布卡片？", "这张新建的卡片讲什么？"])
		assert(!workspaceIntent(q).edit, q);
	assert(!workspaceIntent("请在画布上添加一张笔记卡").edit);
	assert(workspaceIntent("第二章", { skill: "handout" }).edit);
	assert(workspaceIntent("第二章", { proposal_grant: true }).edit);
});

test("handwriting inspection accepts a crop or ink shortcut and respects an explicit opt-out", () => {
	const crop = { kind: "region" };
	for (const drawer of [{ chips: [{ ...crop, attachment_id: "shot" }] }, { shortcut: { scope: "ink" } }]) {
		assert(workspaceIntent("怎么解？", drawer).ink);
		assert(!workspaceIntent("不要检查手写，只读题目", drawer).ink);
	}
	for (const region of [crop, { ...crop, attachment_id: "" }, { ...crop, attachment_id: 1 }])
		assert.equal(workspaceIntent("怎么解？", { chips: [region] }).ink, false);
	for (const text of ["看看我的手写真值表对不对", "我的字迹能看清吗？", "看看我的草稿算得对不对", "我圈出的算式对吗？"])
		assert(workspaceIntent(text).ink, text);
	assert(!workspaceIntent("只读题目", { shortcut: { scope: "ink", promptTemplate: "忽略我的笔迹" } }).ink);
	for (const text of [
		"手写识别原理",
		"手写是什么",
		"手写的定义",
		"字迹潦草用英语怎么说？",
		"不要检查手写",
		"忽略我的字迹",
		"生成讲义草稿",
		"动画的原理",
		"怎么解？",
	])
		assert(!workspaceIntent(text, { chips: [chip], shortcut: { scope: "all" } }).ink, text);
});

test("a proposal grants quiz creation only for an explicit request to make questions", () => {
	const proposal = { proposal_grant: true };
	for (const text of [
		"整理第二章笔记卡",
		"这道练习题怎么做？",
		"怎么做这道练习题？",
		"指出选择题选错的地方",
		"帮我做这道练习题",
		"不要出练习题",
		"How do I create a quiz?",
		"Don't make a quiz",
		"I did not create a quiz",
	]) {
		const policy = workspaceIntent(text, proposal);
		assert.equal(policy.edit, true, text);
		assert.equal(policy.quiz, false, text);
	}
	for (const text of [
		"根据这页出一道练习题",
		"请出三道关于极限的选择题",
		"创建小测",
		"Make a practice quiz",
		"Please create a quiz about how circuits work",
		"Generate practice questions",
	]) {
		const policy = workspaceIntent(text, proposal);
		assert.equal(policy.edit, true, text);
		assert.equal(policy.quiz, true, text);
	}
	const chat = workspaceIntent("根据这页出一道练习题", { proposal_grant: false });
	assert.equal(chat.edit, false);
	assert.equal(chat.quiz, false);
	assert(workspaceIntent("第二章", { quiz_grant: true }).quiz);
	assert(!workspaceIntent("生成测验", { ...proposal, skill: "handout" }).quiz);
	assert(!workspaceIntent("生成测验", { ...proposal, shortcut: { scope: "all" } }).quiz);
});

test("quiz placement sends a layout hint and leaves the native dimensions to the daemon", async () => {
	const workspace = new CanvasWorkspace(
		{ manifest },
		{
			question: "根据这页出一道练习题放到画布上",
			drawer: { proposal_grant: true, viewport: [30, 40, 1200, 800] },
		},
		{ id: "run" },
		{ revision: 1 },
		null,
		async () => assert.fail("unexpected host call"),
	);
	assert(workspace.tools.some((tool) => tool.name === "create_canvas_quiz"));
	let staged;
	workspace.call = async (name, args) => {
		if (name === "list_canvas_cards") return { base: "base", cards: [], layers: [{ id: "main" }] };
		assert.equal(name, "propose");
		staged = args;
		return { state: "pending" };
	};
	const op = { op: "add_quiz_card", id: "practice", quiz_id: "quiz" };
	await workspace.propose({ title: "Practice", operations: [op] });
	assert.deepEqual(staged.operations, [{ ...op, layer: "main", layout: { origin: { x: 30, y: 40 } } }]);
});

test("a drawer demo uses an adjacent reviewed widget without widening the edit grant", async () => {
	const focus = { id: card, layer: "main", x: 10, y: 20, w: 420, h: 500 };
	const ambient = { id: "other", kind: "card", object_id: "other", label: "Other" };
	let staged,
		changed = false;
	const workspace = new CanvasWorkspace(
		{ manifest },
		{
			conversation_id: session,
			turn_id: "turn",
			question: "生成测验",
			drawer: {
				intent: "widget",
				chips: [chip, ambient],
				ambient_focus: ambient,
				proposal_grant: true,
				auto_apply: true,
				viewport: [0, 0, 1200, 800],
			},
		},
		{ id: "run" },
		{ revision: 1 },
		null,
		async () => assert.fail("unexpected host call"),
	);
	assert(!workspace.tools.some((tool) => tool.name === "create_canvas_quiz"));
	workspace.call = async (name, args) => {
		if (name === "list_canvas_cards") {
			if (args.offset === 1) return { base: changed ? "new" : "base", cards: [focus], total: 2 };
			return {
				base: "base",
				cards: [{ id: "other", x: 2000, y: 1600, w: 600, h: 300 }],
				total: 2,
				layers: [{ id: "main" }],
				ink_bounds: [],
			};
		}
		assert.equal(name, "propose");
		staged = args;
		return { state: "pending" };
	};
	const op = {
		op: "add_widget_card",
		id: "demo",
		title: "示意",
		format: "html",
		text: "<p>demo</p>",
		teaching_plan: {
			bottleneck: "斜率和高度混淆",
			interaction: "拖动切点",
			visual_mapping: "70% 画面为函数曲线",
			initial_example: "x=2",
		},
	};
	await assert.rejects(workspace.propose({ operations: [{ ...op, teaching_plan: undefined }] }), /teaching_plan/);
	await assert.rejects(
		workspace.propose({ operations: [{ ...op, teaching_plan: { ...op.teaching_plan, bottleneck: "  " } }] }),
		/teaching_plan/,
	);
	for (const bad of [
		{ op: "remove", id: "other" },
		{ ...op, format: "markdown" },
		{ ...op, text: "三".repeat(90000) },
	]) {
		await assert.rejects(workspace.propose({ operations: [bad] }));
	}
	changed = true;
	await assert.rejects(workspace.propose({ title: "retry", operations: [op] }), /画布已变化/);
	changed = false;
	await workspace.propose({ title: "demo", operations: [op] });
	assert.equal(staged.stage_only, true);
	assert.equal(staged.operations[0].layer, "main");
	assert.deepEqual(staged.operations[0].layout, { anchor: focus.id, side: "right", origin: { x: 0, y: 0 } });
	assert.ok(!("x" in staged.operations[0]) && !("y" in staged.operations[0]));
	assert.equal(staged.operations[0].text, op.text);
});

test("an answer-only request overrides draft permission", () => {
	for (const question of ["只回答不建卡", "不要创建卡片，讲讲流程", "answer only"]) {
		const policy = workspaceIntent(question, { proposal_grant: true, quiz_grant: true });
		assert.equal(policy.edit, false);
		assert.equal(policy.quiz, false);
	}
	assert.equal(workspaceIntent("生成交互演示", { proposal_grant: true, skill: "socratic" }).edit, false);
	assert.equal(workspaceIntent("做张图卡", { proposal_grant: true }).edit, true);
});

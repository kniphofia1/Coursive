import test from "node:test";
import assert from "node:assert/strict";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { CanvasRunner } from "./canvas-agent.mjs";
import { drawerRequest, drawerIntent, DrawerContext, DRAWER_CONTEXT_BYTES } from "./canvas-drawer.mjs";
import { CanvasSignalLearner } from "./canvas-signals.mjs";
import { MemoryStore, canvasMemoryPath, courseMemoryPath } from "./memory.mjs";

const canvas = "lec:L",
	sid = "drawer-1";
const turn = { id: "t", question: "请用流程图解释。", answer: "保存这条。后面是例子。", state: "done" };
const request = {
	canvas_id: canvas,
	drawer: { canvas_id: canvas, session_id: sid, turn_id: "t", viewport: [0, 0, 400, 500], chips: [] },
	lecture_id: "L",
	conversation_id: sid,
	turn_id: "t",
	question: "问题",
	selection: { revision: 2, objects: ["old"] },
};
test("explicit chips take priority when ambient focus reaches the 16-chip limit", () => {
	const chips = Array.from({ length: 16 }, (_, i) => ({
		id: "chip-" + i,
		kind: "card",
		label: "Card",
		object_id: "card-" + i,
	}));
	const ambient = { id: "ambient", kind: "card", label: "Current page", object_id: "current" };
	const merge = (chips, focus) =>
		drawerRequest({ ...request, drawer: { ...request.drawer, chips, ambient_focus: focus } });
	const full = merge(chips, ambient);
	assert.deepEqual(full.drawer.chips, chips);
	assert.deepEqual(
		full.selection.objects,
		chips.map((c) => c.object_id),
	);
	assert.deepEqual(merge(chips.slice(1), ambient).drawer.chips, [...chips.slice(1), ambient]);
	assert.deepEqual(merge(chips, { ...ambient, object_id: chips[0].object_id }).drawer.chips, chips);
});

test("a crop of a PDF page binds that area instead of the page", () => {
	const region = [0.2, 0.3, 0.4, 0.1];
	const chip = {
		id: "crop",
		kind: "card",
		label: "Slides · P3",
		object_id: "pdf",
		anchor: { id: "a", objectId: "pdf", kind: "pdf", page: 3, region },
	};
	const { selection } = drawerRequest({ ...request, drawer: { ...request.drawer, chips: [chip] } });
	assert.deepEqual(selection.selections, { pdf: { object_id: "pdf", region } });
	assert.deepEqual(selection.object_pages, { pdf: 3 });
});

test("drawer runs send only this turn's chips and lazy evidence, even when an earlier turn had an image", async () => {
	const calls = [];
	const manifest = {
		canvas_id: canvas,
		title: "canvas",
		course_id: "course",
		cards: [],
		edges: [],
		files: ["reading.md"],
		truncated: false,
	};
	const runner = new CanvasRunner(
		{
			currentModel: async () => ({ id: "fixture" }),
			runtime: {
				completeSimple: async (_m, input) => {
					const text = JSON.stringify(input.messages);
					assert.match(text, /reading.md/);
					assert.match(text, /canvas memory/);
					assert.doesNotMatch(text, /old-secret|old-pixels|old-marker/);
					assert.equal(input.messages[0].role, "user");
					assert.match(input.messages[0].content[0].text, /解释这个图/);
					assert.equal(input.messages[1].role, "assistant");
					assert.match(input.messages[1].content[0].text, /承接上次/);
					assert.match(text, /非原始证据/);
					assert(input.tools.some((t) => t.name === "search_course_materials"));
					if (!input.messages.some((m) => m.role === "toolResult"))
						return {
							role: "assistant",
							stopReason: "toolUse",
							usage: {},
							content: [
								{ type: "toolCall", name: "read_material_passage", id: "read", arguments: { path: "reading.md" } },
							],
						};
					assert.match(text, /authorized original/);
					return {
						role: "assistant",
						stopReason: "stop",
						usage: {},
						content: [{ type: "text", text: "资料这样说明。 [[e:e1]]" }],
					};
				},
			},
		},
		{
			bindSession: async (c, s) => assert.deepEqual([c, s], [canvas, sid]),
			drawerMemory: async (c, p) => {
				assert.deepEqual([c, p], [canvas, "course"]);
				return "canvas memory";
			},
			loadImage: async () => assert.fail("replayed removed pixels"),
			call: async (method, path, body) => {
				calls.push(path);
				if (path.includes("/manifest?")) return manifest;
				if (path.endsWith("/context")) {
					assert.deepEqual(body.objects, []);
					return { revision: 2, object_ids: [], sources: [] };
				}
				if (path.includes("/conversations/"))
					return {
						turns: [
							{
								...turn,
								id: "old",
								question: "解释这个图",
								answer: "承接上次 [[e:old-marker]]",
								context_key: "previous-selection",
								selected_excerpt: { text: "old-secret" },
								chips: [{ quote: "old-secret" }],
								context_scope: "course",
								attachments: [{ id: "old-pixels" }],
							},
							turn,
						],
					};
				if (path.includes("/folder/passage?"))
					return { path: "reading.md", offset: 0, end: 19, text: "authorized original", fingerprint: "fingerprint" };
				assert.fail(path);
			},
		},
	);
	const started = await runner.start({
		...request,
		question: "再详细一点",
		attachments: [{ id: "old-pixels", sha256: "old" }],
		context_scope: "course",
	});
	await runner.jobs.get(started.id).done;
	const result = runner.status(started.id);
	assert.equal(result.state, "done", result.error);
	assert.equal(result.evidence[0].anchor.original_path, "reading.md");
	assert.equal(calls.filter((p) => p.includes("/folder/passage")).length, 1);
	assert.throws(() => drawerRequest({ ...request, drawer: { ...request.drawer, canvas_id: "lec:B" } }));
});
test("canvas signal learning checks real actions, scopes files, bounds writes and survives replay and failure", async (t) => {
	const dir = await mkdtemp(join(tmpdir(), "coursive-drawer-memory-"));
	t.after(() => rm(dir, { recursive: true, force: true }));
	const store = new MemoryStore(dir);
	await store.init();
	let enabled = false,
		fail = false;
	const answer = { ...turn };
	const call = async (_method, path) => {
		if (fail) throw new Error("offline");
		if (path.includes("/manifest?")) return { canvas_id: canvas, course_id: "course" };
		if (path.endsWith("/sessions")) return { sessions: [sid] };
		if (path.includes("/conversations/")) return { turns: [answer] };
		if (path.endsWith("/document"))
			return { objects: [{ id: "card", type: "text", document_id: answer.id, text: answer.answer }] };
		if (path.endsWith("/drafts"))
			return [{ id: "p", title: "课程梳理。", decision: { state: "accepted" }, operations: [] }];
		assert.fail(path);
	};
	let learner = new CanvasSignalLearner({ store, call, enabled: () => enabled });
	async function deliver(kind, extras = {}) {
		const event = {
			kind,
			canvas_id: canvas,
			session_id: sid,
			event_id: "evt",
			source_id: answer.id,
			summary: answer.question,
			...extras,
		};
		const result = learner.submit(event);
		await learner.work;
		return learner.outcomes.get(canvas + "/" + result.id);
	}
	assert.throws(() => learner.submit({ kind: "chat" }));
	assert.equal(await deliver("answer_pasted", { card_id: "card" }), "disabled");
	enabled = true;
	assert.equal(await deliver("answer_pasted", { card_id: "missing" }), "failed");
	assert.equal(await deliver("answer_pasted", { card_id: "card" }), "saved");
	assert.match((await store.read(canvasMemoryPath(canvas))).content, /保存这条/);
	assert.match((await store.read(canvasMemoryPath(canvas))).content, /answer_pasted -->/);
	assert.notEqual(canvasMemoryPath("lec:A"), canvasMemoryPath("nb:A"));
	// A receipt written by an older host has no kind field. It must still
	// deduplicate after restart and count toward the daily budget.
	const saved = await store.read(canvasMemoryPath(canvas));
	await store.write(canvasMemoryPath(canvas), saved.content.replace(" answer_pasted -->", " -->"), saved.hash);
	learner = new CanvasSignalLearner({ store, call, enabled: () => enabled });
	assert.equal(await deliver("answer_pasted", { card_id: "card" }), "duplicate");
	assert.equal(await deliver("proposal_accepted", { source_id: "p" }), "saved");
	assert.match((await store.read(courseMemoryPath("course"))).content, /课程梳理/);
	const prefs = await store.current("preferences.md");
	await assert.rejects(deliver("explicit_correction", { scope: "preferences" }), /范围无效/);
	assert.equal(await store.current("preferences.md"), prefs);
	assert.equal(await deliver("explicit_correction", { scope: "course" }), "saved");
	assert.match(
		(await store.read(courseMemoryPath("course"))).content,
		/\[学习者纠偏\].*流程图.*explicit_correction -->/,
	);
	assert.match((await store.read(courseMemoryPath("course"))).content, /\[已接受草稿\].*proposal_accepted -->/);
	assert.match((await store.read(canvasMemoryPath(canvas))).content, /\[已贴入回答\]/);
	assert.equal(await deliver("explicit_correction", { session_id: "foreign" }), "failed");
	fail = true;
	assert.equal(await deliver("proposal_accepted", { source_id: "other" }), "failed");
	fail = false;
	for (let i = 0; i < 8; i++) {
		answer.id = "extra-" + i;
		assert.equal(await deliver("answer_pasted", { card_id: "card" }), i === 7 ? "budget" : "saved");
	}
	assert.throws(() =>
		learner.submit({
			kind: "explicit_correction",
			source_id: "t",
			event_id: "evt",
			canvas_id: canvas,
			session_id: sid,
			summary: "电话 13812345678",
		}),
	);
});

test("sixteen richly annotated focus chips stay within the serialized UTF-8 prompt budget", () => {
	const text = "😀漢".repeat(2000);
	const chips = Array.from({ length: 16 }, (_, i) => ({
		id: "chip-" + i,
		kind: "passage",
		label: "段落" + i,
		quote: text.slice(0, 4000),
		anchor: { objectId: "card-" + i, start: 20, end: 60, quote: text, stroke_ids: ["stroke".repeat(100)] },
	}));
	const sources = chips.map((c) => ({ id: c.id, label: c.label, anchor: c.anchor, text }));
	const drawer = new DrawerContext(
		"/canvas",
		{ canvas_id: canvas, cards: [], files: [] },
		chips,
		[{ text: "历史记忆" }],
		null,
	);
	const raw = drawer.prompt({ sources }),
		prompt = JSON.parse(raw);
	assert(Buffer.byteLength(raw) <= DRAWER_CONTEXT_BYTES);
	assert.equal(prompt.truncated, true);
	assert.equal(prompt.focus.length, 16);
	assert.equal(prompt.attached.length, 16);
	for (const item of prompt.focus) {
		assert(item.text.length > 0);
		assert.equal(item.anchor.start, 20);
	}
	assert.doesNotMatch(raw, /stroke_ids/);
});

test("markdown passage chip without raw start/end still forwards quote as selected_excerpt and user focus", async () => {
	const quote = "符号接地问题（Symbol Grounding）正是语言学到现代多模态大模型的一条暗线";
	const passageReq = {
		...request,
		drawer: {
			...request.drawer,
			chips: [
				{
					id: "chip-md",
					kind: "passage",
					label: "第 1 讲：绪论",
					object_id: "note-01",
					quote,
					anchor: { id: "md-0-10-46", objectId: "note-01", kind: "text", start: 0, end: 0, quote },
				},
			],
		},
		question: "给我讲讲，有点没懂",
	};
	const parsed = drawerRequest(passageReq);
	assert.deepEqual(parsed.selected_excerpt, { object_id: "note-01", text: quote });
	assert.deepEqual(parsed.selection.objects, ["note-01"]);

	const manifest = {
		canvas_id: canvas,
		title: "canvas",
		course_id: "",
		cards: [],
		edges: [],
		files: [],
		truncated: false,
	};
	const runner = new CanvasRunner(
		{
			currentModel: async () => ({ id: "fixture" }),
			runtime: {
				completeSimple: async (_m, input) => {
					const joined = JSON.stringify(input.messages);
					assert.match(joined, /用户在本轮划选并重点提问的原文片段/);
					assert.match(joined, /符号接地问题/);
					assert.match(input.systemPrompt, /不要在回复中暴露内部卡片 ID/);
					return {
						role: "assistant",
						stopReason: "stop",
						usage: {},
						content: [{ type: "text", text: "这段话讲的是符号与真实世界含义的对应关系。" }],
					};
				},
			},
		},
		{
			bindSession: async () => {},
			drawerMemory: async () => "",
			call: async (_method, path) => {
				if (path.includes("/manifest?")) return manifest;
				if (path.endsWith("/context"))
					return {
						revision: 2,
						object_ids: ["note-01"],
						sources: [
							{
								id: "note-01",
								label: "第 1 讲：绪论",
								kind: "text",
								text: "整张第 1 讲很长的内容……" + quote,
								anchor: { id: "object-note-01", objectId: "note-01", kind: "text" },
							},
						],
					};
				if (path.includes("/conversations/"))
					return { turns: [{ id: "t", question: "给我讲讲，有点没懂", state: "running" }] };
				assert.fail(path);
			},
		},
	);
	const started = await runner.start(passageReq);
	await runner.jobs.get(started.id).done;
	const result = runner.status(started.id);
	assert.equal(result.state, "done", result.error);
	assert.match(result.answer, /符号与真实世界含义/);
});

test("streaming forwards thinking_delta and keeps Chinese quotations streaming without freezing", async () => {
	const canvas = "nb:" + "c".repeat(32);
	const manifest = {
		canvas_id: canvas,
		title: "canvas",
		course_id: "",
		cards: [],
		edges: [],
		files: [],
		truncated: false,
	};
	const observedPartial = [];
	let runnerRef = null,
		jobId = "";
	const runner = new CanvasRunner(
		{
			currentModel: async () => ({ id: "fixture" }),
			runtime: {
				streamSimple: () => {
					const events = [
						{ type: "thinking_delta", delta: "先拆解" },
						{ type: "thinking_delta", delta: "符号性" },
						{ type: "text_delta", delta: "对比「老板给小王画大饼」和“第二句”" },
						{ type: "text_delta", delta: "，继续流式输出[[e:e1]]" },
					];
					return {
						async *[Symbol.asyncIterator]() {
							for (const ev of events) {
								yield ev;
								await new Promise((r) => setTimeout(r, 95));
								if (runnerRef && jobId) {
									const snap = runnerRef.status(jobId);
									if (snap.partial_answer) observedPartial.push(snap.partial_answer);
								}
							}
						},
						async result() {
							return {
								role: "assistant",
								stopReason: "stop",
								usage: {},
								content: [
									{ type: "thinking", thinking: "先拆解符号性" },
									{ type: "text", text: "对比「老板给小王画大饼」和“第二句”，继续流式输出" },
								],
							};
						},
					};
				},
			},
		},
		{
			bindSession: async () => {},
			drawerMemory: async () => "",
			call: async (_method, path) => {
				if (path.includes("/manifest?")) return manifest;
				if (path.endsWith("/context")) return { revision: 1, object_ids: [], sources: [] };
				if (path.includes("/conversations/")) return { turns: [{ id: "t1", question: "讲讲", state: "running" }] };
				assert.fail(path);
			},
		},
	);
	runnerRef = runner;
	const started = await runner.start({
		canvas_id: canvas,
		notebook_id: canvas,
		conversation_id: "drawer-c",
		turn_id: "t1",
		selection: { revision: 1 },
		drawer: { canvas_id: canvas, session_id: "drawer-c", turn_id: "t1", viewport: [0, 0, 800, 600], chips: [] },
		question: "讲讲",
	});
	jobId = started.id;
	await runner.jobs.get(jobId).done;
	const done = runner.status(jobId);
	assert.equal(done.state, "done", done.error);
	assert.equal(done.thinking, "先拆解符号性");
	assert.ok(done.thinking_ms >= 1);
	assert.ok(observedPartial.some((p) => p.includes("对比「老板给小王画大饼」和“第二句”")));
	assert.ok(observedPartial.every((p) => !p.includes("[[e:")));
});

test("block pins verify the originating turn, deduplicate by block and compact memory", async (t) => {
	const { createHash } = await import("node:crypto");
	const dir = await mkdtemp(join(tmpdir(), "coursive-pin-"));
	t.after(() => rm(dir, { recursive: true, force: true }));
	const store = new MemoryStore(dir);
	await store.init();
	const blocks = ["One", "Two"].map((title) => "~~~ui:steps\ntitle: " + title + "\n1. detail\n~~~");
	const answer = blocks.join("\n");
	const call = async (_method, path) => {
		if (path.includes("/manifest?")) return { canvas_id: canvas, course_id: "course" };
		if (path.endsWith("/sessions")) return { sessions: [sid] };
		if (path.includes("/conversations/")) return { turns: [{ ...turn, answer }] };
		if (path.endsWith("/document"))
			return {
				objects: [
					...blocks.map((b, i) => ({
						id: "c" + i,
						type: "text",
						document_id: turn.id,
						text: "# " + ["One", "Two"][i] + "\n\n" + b,
					})),
					{ id: "all", type: "text", document_id: turn.id, text: answer },
				],
			};
		assert.fail(path);
	};
	const learner = new CanvasSignalLearner({ store, call, enabled: () => true });
	async function send(card, block) {
		const suffix = block ? "#" + createHash("sha256").update(block).digest("hex").slice(0, 16) : "";
		const result = learner.submit({
			kind: "answer_pasted",
			canvas_id: canvas,
			session_id: sid,
			event_id: "evt",
			source_id: turn.id + suffix,
			card_id: card,
			summary: "",
		});
		await learner.work;
		return learner.outcomes.get(canvas + "/" + result.id);
	}
	assert.equal(await send("c1", blocks[0]), "failed");
	assert.equal(await send("c0", blocks[0]), "saved");
	assert.equal(await send("c1", blocks[1]), "saved");
	assert.equal(await send("c1", blocks[1]), "duplicate");
	assert.equal(await send("all"), "saved");
	const memory = (await store.read(canvasMemoryPath(canvas))).content;
	assert.match(memory, /已展示交互组件/);
	assert.doesNotMatch(memory, /~~~|1\. detail/);
});

test("drawer intents are bounded and do not grant tools", () => {
	assert.match(drawerIntent("transcribe"), /存疑.*严禁改错/);
	assert.doesNotMatch(drawerIntent("hint"), /ui:steps/);
	assert.match(drawerIntent("check"), /先逐行复述/);
	const use = (intent) => drawerRequest({ ...request, drawer: { ...request.drawer, intent } });
	assert.throws(() => use("__proto__"));
	assert.equal(use("quiz").drawer.quiz_grant, undefined);
	assert.equal(use("widget").drawer.quiz_grant, false);
});

test("custom shortcut templates remain bounded user input and never grant unattended writes", () => {
	const send = (shortcut) =>
		drawerRequest({
			...request,
			question: shortcut.label,
			drawer: {
				...request.drawer,
				intent: "custom",
				shortcut,
				proposal_grant: true,
				quiz_grant: true,
				auto_apply: true,
			},
		});
	const shortcut = { label: "演示", scope: "all", promptTemplate: "演".repeat(2000), outputMode: "reply" };
	const reply = send(shortcut);
	assert.equal(reply.question, shortcut.label);
	assert.equal(reply.drawer.proposal_grant, false);
	assert.equal(reply.drawer.quiz_grant, false);
	assert.equal(reply.drawer.auto_apply, false);
	const widget = send({ ...shortcut, outputMode: "widget" });
	assert.equal(widget.drawer.proposal_grant, true);
	assert.equal(widget.drawer.quiz_grant, false);
	assert.equal(send({ ...shortcut, outputMode: "collect", target: "note" }).drawer.proposal_grant, false);
	for (const bad of [
		{ promptTemplate: shortcut.promptTemplate + "!" },
		{ outputMode: "delete" },
		{ scope: "unknown" },
		{ label: "" },
		{ outputMode: "collect" },
	]) {
		assert.throws(() => send({ ...shortcut, ...bad }));
	}
	assert.throws(() => drawerRequest({ ...request, drawer: { ...request.drawer, intent: "custom" } }));
});

test("the shortcut template reaches only the current user message and a reply has no proposal tool", async () => {
	const shortcut = { label: "要点", scope: "all", outputMode: "reply", promptTemplate: "列出三个重要概念。" };
	const runner = new CanvasRunner(
		{
			currentModel: async () => ({ id: "fixture" }),
			runtime: {
				completeSimple: async (_m, input) => {
					const current = input.messages.at(-1);
					assert.equal(current.role, "user");
					assert.ok(current.content.some((part) => part.text === shortcut.promptTemplate));
					assert.ok(!input.systemPrompt.includes(shortcut.promptTemplate));
					assert.ok(!input.tools.some((t) => t.name === "propose"));
					return { role: "assistant", stopReason: "stop", usage: {}, content: [{ type: "text", text: "三点如下。" }] };
				},
			},
		},
		{
			bindSession: async () => {},
			drawerMemory: async () => "",
			call: async (_method, path) => {
				if (path.includes("/manifest?"))
					return {
						canvas_id: canvas,
						title: "canvas",
						course_id: "",
						cards: [],
						edges: [],
						files: [],
						truncated: false,
					};
				if (path.endsWith("/context")) return { revision: 2, object_ids: [], sources: [] };
				if (path.includes("/conversations/"))
					return { turns: [{ id: "t", question: shortcut.label, state: "running" }] };
				assert.fail(path);
			},
		},
	);
	const started = await runner.start({
		...request,
		question: shortcut.label,
		drawer: { ...request.drawer, intent: "custom", shortcut },
	});
	await runner.jobs.get(started.id).done;
	const result = runner.status(started.id);
	assert.equal(result.state, "done", result.error);
	assert.equal(result.answer, "三点如下。");
});

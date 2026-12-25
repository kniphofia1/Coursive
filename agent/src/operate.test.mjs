import assert from "node:assert/strict";
import { mkdir, mkdtemp, rename, rm, rmdir } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { Bot } from "./bot.mjs";
import { replaceFile } from "./atomic-file.mjs";
import { TaskScheduler } from "./tasks.mjs";
import {
	applyOperationProposal, checkSetting, dismissOperationProposal, MAX_DOWNLOAD,
	operateTools, operationAct, runOp, SETTINGS, undoOperationProposal,
} from "./operate.mjs";

async function setup(over = {}) {
	const dir = await mkdtemp(join(tmpdir(), "coursive-operate-"));
	const bot = new Bot(dir);
	await bot.load();
	const calls = [];
	const daemon = {
		"GET /api/settings": { "download.video_parallel": 2, "asr.concurrency": 2 },
		"GET /api/jobs": [
			{ id: "j1", state: "running", title: "第 1 节", kind: "video" },
			{ id: "j2", state: "paused", title: "第 2 节", kind: "video" },
			{ id: "j3", state: "queued", title: "第 3 节", kind: "slides" },
		],
		"GET /api/courses": [{ id: "c1", title: "高等数学", alias: "", pinned: false, hidden: false, color: "" }],
		"GET /api/lectures/l1": { lecture: { id: "l1", canvasId:"lec:l1", title: "第 1 节", date: "2026-09-01", has_playback: true, assets: [] } },
		"GET /api/courses/c1/lectures": {
			course: { id: "c1", title: "高等数学" },
			lectures: [
				{ id: "l4", title: "第 4 节", date: "2026-09-22", has_playback: true, assets: [], segments: 0 },
				{ id: "l2", title: "第 2 节", date: "2026-09-08", has_playback: true, assets: ["video"], segments: 0 },
				{ id: "l1", title: "第 1 节", date: "2026-09-01", has_playback: true, assets: ["video"], segments: 120 },
				{ id: "l3", title: "第 3 节", date: "2026-09-15", has_playback: true, assets: [], segments: 0 },
				{ id: "l5", title: "第 5 节", date: "2026-09-29", has_playback: false, assets: [], segments: 0 },
			],
		},
		...over.daemon,
	};
	const api = async (method, path, body) => {
		calls.push({ method, path, body });
		const k = `${method} ${path}`;
		if (k in daemon) return daemon[k];
		if (k === "POST /api/jobs") return body.lecture_ids.flatMap((id) => body.kinds.map((kind) => ({ id: `${id}-${kind}`, lecture_id: id, kind, state: "queued" })));
		if (method === "GET") throw Object.assign(new Error("not found"), { status: 404 });
		return { ok: true, changed: body?.ids?.length ?? 0 };
	};
	const prefs = { provider: "p", model: "m1", thinking: "medium", approval: over.approval ?? "auto" };
	const deps = {
		bot,
		api,
		appState: () => ({ textScale: 1, themeMode: "system" }),
		pipeline: {
			prefs,
			describe: async () => ({ providers: [{ id: "p", models: [{ id: "m1", available: true }, { id: "m2", available: true }, { id: "m3", available: false }] }] }),
			setPrefs: async (patch) => Object.assign(prefs, patch),
		},
		tasks: { create: async (t) => ({ id: "t1", ...t }), remove: async () => {} },
		plugins: { list: async () => [{ id: "demo", name: "Demo", enabled: true }], update: async () => {} },
	};
	const tools = Object.fromEntries(operateTools(deps, over.conv).map((t) => [t.name, t]));
	return { bot, calls, deps, dir, tools, prefs, done: () => rm(dir, { recursive: true, force: true }) };
}

const taskInput = { name: "周复习", prompt: "复习本周课程", schedule: { type: "daily", time: "20:00" } };

function createTaskStore(dir, afterCommit) {
	return new TaskScheduler(dir, undefined, {
		commit: async (_revision, content) => {
			await replaceFile(join(dir, "tasks.json"), content);
			await afterCommit?.();
		},
	});
}

async function blockProposalFile(bot) {
	const file = bot.proposalsFile;
	const previous = file + ".previous";
	await rename(file, previous);
	await mkdir(file);
	return async () => {
		await rmdir(file);
		await rename(previous, file);
	};
}

test("a failed proposal publication leaves an ordinary card pending in memory and on reopen", async (t) => {
	const { bot, dir, done } = await setup();
	t.after(done);
	const { id } = await bot.propose({ kind: "app", title: "缩放", op: { type: "app", set: { textScale: 1.2 } } });
	let restore;
	try {
		await assert.rejects(bot.transition(id, ["pending"], "applied", async () => {
			restore = await blockProposalFile(bot);
			return { app: { textScale: 1.2 } };
		}));
		assert.equal(bot.proposal(id).state, "pending");
		assert.equal(bot.proposal(id).result, undefined);
	} finally {
		await restore?.();
	}
	const reopened = new Bot(dir);
	await reopened.load();
	assert.equal(reopened.proposal(id).state, "pending");
});

test("automatic apply keeps the operation error if a refreshed snapshot has lost the card", async (t) => {
	const { bot, deps, done } = await setup({ approval: "auto" });
	t.after(done);
	const original = Object.assign(new Error("原始操作错误"), { status: 503 });
	deps.api = async () => {
		await replaceFile(bot.proposalsFile, "[]");
		throw original;
	};
	await assert.rejects(operationAct(deps)({
		kind: "quiz",
		title: "复习",
		doneTitle: "已生成复习题",
		said: () => "已生成",
		op: { type: "new_quiz", receipt: true, quiz: { title: "复习" } },
	}), (error) => error === original);
});

test("applying the same task card after a lost proposal result does not create a second task", async (t) => {
	const { bot, deps, dir, tools, done } = await setup({ approval: "ask" });
	t.after(done);
	let interrupt = true;
	let restore;
	const scheduler = createTaskStore(dir, async () => {
		if (interrupt) {
			interrupt = false;
			restore = await blockProposalFile(bot);
		}
	});
	deps.tasks = scheduler;
	const card = await tools.create_task.execute("call", taskInput);
	const id = card.details.proposal.id;
	await assert.rejects(applyOperationProposal(id, deps));
	assert.equal(bot.proposal(id).state, "pending");
	const [task] = scheduler.list();
	assert.ok(task);
	await restore();

	const restarted = new Bot(dir);
	await restarted.load();
	deps.bot = restarted;
	const tasks = createTaskStore(dir, async () => {
		if (interrupt) {
			interrupt = false;
			restore = await blockProposalFile(restarted);
		}
	});
	deps.tasks = tasks;
	await tasks.load();
	await tasks.update(task.id, { name: "我手改的名字" });
	await assert.rejects(dismissOperationProposal(id, deps), { status: 409 });
	const applied = await applyOperationProposal(id, deps);
	assert.equal(applied.result.task_id, task.id);
	assert.equal(applied.undoable, true);
	assert.deepEqual(tasks.list().map((task) => task.name), ["我手改的名字"]);
	interrupt = true;
	await assert.rejects(undoOperationProposal(id, deps));
	assert.equal(restarted.proposal(id).state, "applied");
	assert.deepEqual(tasks.list(), []);
	await restore();
	assert.equal((await undoOperationProposal(id, deps)).state, "undone");
	assert.deepEqual(tasks.list(), []);
	await assert.rejects(undoOperationProposal(id, deps), { status: 409 });
});

test("automatic task creation saves the card first and cannot recreate a manually deleted task", async (t) => {
	const { bot, deps, dir, tools, done } = await setup();
	t.after(done);
	let interrupt = true;
	let restore;
	deps.tasks = createTaskStore(dir, async () => {
		if (interrupt) {
			interrupt = false;
			restore = await blockProposalFile(bot);
		}
	});
	await mkdir(bot.proposalsFile);
	await assert.rejects(tools.create_task.execute("blocked", taskInput));
	assert.deepEqual(deps.tasks.list(), []);
	await rmdir(bot.proposalsFile);
	const result = await tools.create_task.execute("recorded", taskInput);
	const { id, state } = result.details.proposal;
	assert.equal(state, "pending");
	const [task] = deps.tasks.list();
	assert.ok(task);
	await restore();
	await deps.tasks.remove(task.id);
	const restarted = new Bot(dir);
	await restarted.load();
	deps.bot = restarted;
	deps.tasks = createTaskStore(dir);
	await assert.rejects(applyOperationProposal(id, deps), { status: 410 });
	assert.equal(restarted.proposal(id).state, "pending");
	assert.equal((await dismissOperationProposal(id, deps)).state, "dismissed");
	assert.deepEqual(deps.tasks.list(), []);
});

test("automatic task creation rechecks approval and refuses new write grants", async (t) => {
	const { bot, deps, dir, prefs, tools, done } = await setup();
	t.after(done);
	deps.tasks = createTaskStore(dir);
	const propose = bot.propose.bind(bot);
	bot.propose = async (...args) => {
		const result = await propose(...args);
		prefs.approval = "ask";
		return result;
	};
	const afterSwitch = await tools.create_task.execute("before-switch", taskInput);
	assert.equal(afterSwitch.details.proposal.state, "pending");
	assert.deepEqual(deps.tasks.list(), []);
	bot.propose = propose;
	prefs.approval = "auto";
	await assert.rejects(tools.create_task.execute("needs-approval", { ...taskInput, writes: ["notes"] }), { status: 400 });
	assert.deepEqual(deps.tasks.list(), []);
});

test("a replaced task card cannot substitute a different operation during automatic creation", async (t) => {
	const { bot, calls, deps, dir, tools, done } = await setup();
	t.after(done);
	deps.tasks = createTaskStore(dir);
	const propose = bot.propose.bind(bot);
	bot.propose = async (...args) => {
		const saved = await propose(...args);
		await replaceFile(bot.proposalsFile, JSON.stringify([{
			...saved,
			op: { type: "delete_files", kinds: ["video"], lecture_ids: ["l1"] },
		}]));
		return saved;
	};
	await assert.rejects(tools.create_task.execute("replaced", taskInput), { status: 409 });
	assert.deepEqual(calls, []);
	assert.deepEqual(deps.tasks.list(), []);
});

test("a task card with an older recorded task ID reconciles without creating another task", async (t) => {
	const { bot, deps, dir, done } = await setup({ approval: "ask" });
	t.after(done);
	deps.tasks = createTaskStore(dir);
	const existing = await deps.tasks.create(taskInput);
	const proposal = await bot.propose({
		kind: "task",
		title: "已有任务",
		op: { type: "task", task: taskInput },
		result: { task_id: existing.id },
	});
	await assert.rejects(dismissOperationProposal(proposal.id, deps), { status: 409 });
	const result = await applyOperationProposal(proposal.id, deps);
	assert.equal(result.result.task_id, existing.id);
	assert.deepEqual(deps.tasks.list().map(task => task.id), [existing.id]);
});

test("material batches reject unrequested writes and use one approval and undo", async () => {
	const conv = { course_id: "c1", lastUser: "这份课件写了什么？" };
	const { bot, tools, deps, calls, prefs, done } = await setup({
		approval: "ask",
		conv,
		daemon: {
			"POST /api/courses/c1/material-files/batches": { id: "b1", lines: ["旧.pdf → 新.pdf"] },
		},
	});
	const input = { edits: [{ op: "rename", path: "旧.pdf", name: "新.pdf", version: "a".repeat(64) }] };
	try {
		await assert.rejects(tools.organize_course_files.execute("1", input), /本轮用户消息/);
		assert.equal(calls.length, 0);
		conv.lastUser = "把课件改名";
		const pending = await tools.organize_course_files.execute("2", input);
		assert.equal(pending.details.proposal.state, "pending");
		assert.deepEqual(calls.map((r) => r.path), ["/api/courses/c1/material-files/batches"]);
		const proposal = bot.proposal(pending.details.proposal.id);
		await runOp(proposal.op, deps);
		await runOp(proposal.undo, deps);
		assert.deepEqual(calls.slice(-2).map((r) => r.path), [
			"/api/material-file-batches/b1/apply", "/api/material-file-batches/b1/undo",
		]);
		prefs.approval = "auto";
		const applied = await tools.organize_course_files.execute("3", input);
		assert.equal(calls.at(-1).path, "/api/material-file-batches/b1/apply");
		assert.equal(bot.proposal(applied.details.app.proposal_id).state, "applied");
		const update = { ...input, edits: [{ ...input.edits[0], op: "edit_markdown" }] };
		const change = await tools.organize_course_files.execute("4", update);
		assert.equal(change.details.proposal.state, "pending");
		await bot.transition(change.details.proposal.id, ["pending"], "dismissed");
		assert.equal(bot.proposal(change.details.proposal.id).state, "dismissed");
		assert.equal(calls.at(-1).path, "/api/courses/c1/material-files/batches");
		await assert.rejects(tools.organize_course_files.execute("4", { ...input, course_id: "c2" }), /明确指定课程/);
	} finally {
		await done();
	}
});

test("a course material card recovers apply and undo when the card write fails", async (t) => {
	const { bot, deps, dir, done } = await setup();
	t.after(done);
	const { id } = await bot.propose({
		kind: "course_files", title: "整理资料",
		op: { type: "course_files", id: "batch" },
		undo: { type: "undo_course_files", id: "batch" },
	});
	let state = "pending";
	let interrupt = true;
	let restore;
	deps.api = async (method, path) => {
		if (method === "GET") return { state };
		assert.equal(method, "POST");
		const target = path.endsWith("/undo") ? "undone" : "applied";
		assert.equal(path, `/api/material-file-batches/batch/${target === "applied" ? "apply" : "undo"}`);
		if (interrupt) {
			interrupt = false;
			state = target;
			restore = await blockProposalFile(deps.bot);
		}
		assert.equal(state, target);
		return { state };
	};
	await assert.rejects(applyOperationProposal(id, deps));
	assert.equal(state, "applied");
	assert.equal(bot.proposal(id).state, "pending");
	await restore();

	const restarted = new Bot(dir);
	await restarted.load();
	deps.bot = restarted;
	await assert.rejects(dismissOperationProposal(id, deps), /资料已经整理/);
	assert.equal(restarted.proposal(id).state, "pending");
	assert.equal((await applyOperationProposal(id, deps)).state, "applied");

	interrupt = true;
	await assert.rejects(undoOperationProposal(id, deps));
	assert.equal(state, "undone");
	assert.equal(restarted.proposal(id).state, "applied");
	await restore();
	assert.equal((await undoOperationProposal(id, deps)).state, "undone");
});

test("automatic material organization persists its recovery card before making the write", async (t) => {
	const { bot, deps, tools, calls, done } = await setup({
		conv: { course_id: "c1", lastUser: "把课件改名" },
		daemon: { "POST /api/courses/c1/material-files/batches": { id: "b1", lines: ["旧.pdf → 新.pdf"] } },
	});
	t.after(done);
	const input = { edits: [{ op: "rename", path: "旧.pdf", name: "新.pdf", version: "a".repeat(64) }] };
	await mkdir(bot.proposalsFile);
	await assert.rejects(tools.organize_course_files.execute("blocked", input));
	assert.deepEqual(calls.map((r) => r.path), ["/api/courses/c1/material-files/batches"]);
	await rmdir(bot.proposalsFile);

	const result = await tools.organize_course_files.execute("retry", input);
	assert.equal(bot.proposal(result.details.app.proposal_id).undo.id, "b1");
	const pending = await bot.propose({
		kind: "course_files", title: "整理资料",
		op: { type: "course_files", id: "expired" },
	});
	await assert.rejects(dismissOperationProposal(pending.id, deps), /暂时无法确认/);
	assert.equal(bot.proposal(pending.id).state, "pending");
	deps.api = async () => ({ state: "missing" });
	assert.equal((await dismissOperationProposal(pending.id, deps)).state, "dismissed");
});

test("the registry validates values and lists no secret", () => {
	assert.equal(checkSetting("textScale", 1.2), 1.2);
	assert.throws(() => checkSetting("textScale", 3), /0.8–1.5/);
	assert.throws(() => checkSetting("seekStepSec", 7.5), /整数/);
	assert.throws(() => checkSetting("themeMode", "blue"), /system/);
	assert.throws(() => checkSetting("mineru.token", "x"), /不能修改/);
	assert.throws(() => checkSetting("download.rate_limit", 3), /不能修改/);
	for (const k of Object.keys(SETTINGS)) assert.doesNotMatch(k, /token|key|password|secret|auth|root/i);
});

test("ordinary app preferences apply with undo; batches wait for confirmation", async () => {
	const { tools, bot, deps, calls, prefs, done } = await setup();
	try {
		const direct = await tools.change_settings.execute("1", { changes: [{ key: "textScale", value: 1.2 }] });
		assert.deepEqual(direct.details.app.set, { textScale: 1.2 });
		assert.equal(bot.proposal(direct.details.app.proposal_id).undo.app.textScale, 1);
		const batch = await tools.change_settings.execute("2", { changes: [{ key: "contrast", value: "high" }, { key: "model", value: "p/m2" }] });
		assert.equal(batch.details.proposal.state, "pending");
		assert.equal(prefs.model, "m1");
		const applied = await runOp(bot.proposal(batch.details.proposal.id).op, deps);
		assert.deepEqual(applied, { app: { contrast: "high" } });
		assert.equal(prefs.model, "m2");
		await assert.rejects(tools.change_settings.execute("3", { changes: [{ key: "model", value: "p/m3" }] }), /不可用/);
		await assert.rejects(runOp({ type: "settings", daemon: { "transcript.delete_video": true } }, deps), /运行配置/);
		await assert.rejects(runOp({ type: "settings", agent: { approval: "auto" } }, deps), /不能修改/);
		assert.equal(calls.some((c) => c.path === "/api/settings"), false);
	} finally {
		await done();
	}
});

test("ask mode holds application actions until the user applies them", async () => {
	const { tools, bot, calls, deps, done } = await setup({ approval: "ask" });
	try {
		const r = await tools.open_page.execute("1", { target: "lecture", lecture_id: "l1" });
		assert.equal(r.details.proposal.state, "pending");
		assert.equal(r.details.app, undefined);
		assert.deepEqual(await runOp(bot.proposal(r.details.proposal.id).op, deps), {
			app_op: { op: "open", lecture_id: "l1", target: "lecture" },
		});
		const d = await tools.download.execute("2", { course_id: "c1", latest: 1, kinds: ["video"] });
		assert.equal(d.details.proposal.state, "pending");
		assert.equal(calls.filter((c) => c.method === "POST").length, 0);
		assert.match(d.content[0].text, /不要声称/);
	} finally {
		await done();
	}
});

test("download jobs pause and cancel with their undo", async () => {
	const { tools, bot, deps, calls, done } = await setup();
	try {
		const r = await tools.manage_downloads.execute("1", { action: "pause" });
		assert.equal(r.details.proposal.state, "pending");
		assert.equal(calls.filter((c) => c.method === "POST").length, 0);
		await runOp(bot.proposal(r.details.proposal.id).op, deps);
		assert.deepEqual(calls.at(-1), { method: "POST", path: "/api/jobs/bulk", body: { action: "pause", ids: ["j1", "j3"] } });
		assert.deepEqual(bot.proposal(r.details.proposal.id).undo, { type: "jobs", action: "resume", ids: ["j1", "j3"] });
		const none = await tools.manage_downloads.execute("2", { action: "retry" });
		assert.match(none.content[0].text, /没有符合条件/);
		const c = await tools.manage_downloads.execute("3", { action: "cancel", job_ids: ["j2"] });
		const undo = bot.proposal(c.details.app.proposal_id).undo;
		assert.equal(undo.type, "requeue");
		await runOp(undo, deps);
		assert.deepEqual(calls.at(-1), { method: "POST", path: "/api/jobs", body: { lecture_ids: [undefined], kinds: ["video"] } });
	} finally {
		await done();
	}
});

test("download picks a course's lectures by date or latest and skips what is local", async () => {
	const { tools, bot, calls, done } = await setup();
	try {
		const r = await tools.download.execute("1", { course_id: "c1", from: "2026-09-01", to: "2026-09-15", kinds: ["video", "transcript"] });
		const posts = calls.filter((c) => c.method === "POST");
		// l1 has both, l2 needs only the transcript, l3 needs both.
		assert.deepEqual(
			posts.map((c) => c.body),
			[
				{ lecture_ids: ["l2"], kinds: ["transcript"] },
				{ lecture_ids: ["l3"], kinds: ["video", "transcript"] },
			],
		);
		assert.match(r.content[0].text, /1 节已在本机/);
		const p = bot.proposal(r.details.app.proposal_id);
		assert.equal(p.state, "applied");
		assert.deepEqual(p.undo, { type: "jobs", action: "cancel", ids: ["l2-transcript", "l3-video", "l3-transcript"] });
		await tools.download.execute("2", { course_id: "c1", latest: 2, kinds: ["slides"] });
		assert.deepEqual(calls.at(-1).body, { lecture_ids: ["l3", "l4"], kinds: ["slides"] }, "latest counts recorded lectures only");
		const none = await tools.download.execute("3", { course_id: "c1", to: "2026-09-01", kinds: ["video", "transcript"] });
		assert.match(none.content[0].text, /不用下载/);
		await assert.rejects(tools.download.execute("4", { lecture_ids: ["nope"], kinds: ["video"] }), /没有节次/);
		await assert.rejects(tools.download.execute("5", { kinds: ["video"] }), /course_id/);
		await assert.rejects(tools.download.execute("6", { course_id: "c1", from: "9月1日", kinds: ["video"] }), /YYYY-MM-DD/);
	} finally {
		await done();
	}
});

test("download undo leaves jobs that were already running", async () => {
	const { tools, bot, done } = await setup({ daemon: { "GET /api/jobs": [{ id: "l3-video", state: "running", kind: "video" }] } });
	try {
		const r = await tools.download.execute("1", { lecture_ids: ["l1"], kinds: ["video"] });
		assert.deepEqual(bot.proposal(r.details.app.proposal_id).undo, { type: "jobs", action: "cancel", ids: ["l1-video"] });
		assert.ok(MAX_DOWNLOAD >= 50);
	} finally {
		await done();
	}
});

test("deleting files always waits for a card", async () => {
	const { tools, bot, deps, calls, done } = await setup();
	try {
		const d = await tools.delete_files.execute("1", { lecture_ids: ["l1"], kinds: ["video"] });
		assert.equal(d.details.proposal.state, "pending");
		assert.equal(calls.filter((c) => c.method === "DELETE").length, 0);
		await runOp(bot.proposal(d.details.proposal.id).op, deps);
		assert.deepEqual(calls.at(-1), { method: "DELETE", path: "/api/lectures/l1/assets/video", body: undefined });
		await runOp({ type: "delete_files", lecture_id: "l1", kinds: ["slides"] }, deps);
		assert.equal(calls.at(-1).path, "/api/lectures/l1/assets/slides", "older cards still apply");
	} finally {
		await done();
	}
});

test("course changes apply at once and undo to the previous values", async () => {
	const { tools, bot, deps, calls, done } = await setup();
	try {
		const r = await tools.manage_course.execute("1", { course_id: "c1", pinned: true, color: "teal" });
		assert.deepEqual(calls.at(-1), { method: "PATCH", path: "/api/courses/c1", body: { pinned: true, color: "#2E6E6A" } });
		const p = bot.proposal(r.details.app.proposal_id);
		await runOp(p.undo, deps);
		assert.deepEqual(calls.at(-1).body, { pinned: false, color: "" });
		await assert.rejects(tools.manage_course.execute("2", { course_id: "c9", pinned: true }), /没有课程/);
	} finally {
		await done();
	}
});

test("tasks are undoable and plugin authorization is user-only", async () => {
	const { tools, bot, done } = await setup();
	try {
		await assert.rejects(tools.create_task.execute("1", { name: "x", prompt: "y", schedule: { type: "daily", time: "25:00" } }), /HH:MM/);
		const task = { name: "周复习", prompt: "复习本周课程", schedule: { type: "weekly", days: [7], time: "20:00" } };
		await assert.rejects(tools.create_task.execute("2", {...task, writes: ["notes"]}), {status: 400});
		const r = await tools.create_task.execute("2", task);
		assert.deepEqual(bot.proposal(r.details.app.proposal_id).undo, { type: "delete_task", id: "t1" });
		assert.equal(tools.toggle_plugin, undefined);
	} finally {
		await done();
	}
});

test("list_downloads reports states, progress and errors", async () => {
	const { tools, done } = await setup({
		daemon: {
			"GET /api/jobs": [
				{ id: "a", state: "running", title: "第 1 节", kind: "video", progress: 0.426, course_id: "c1" },
				{ id: "b", state: "failed", title: "第 2 节", kind: "transcript", error: "网络中断", course_id: "c1" },
				{ id: "c", state: "done", title: "第 3 节", kind: "slides", course_id: "c2" },
			],
		},
	});
	try {
		const r = (await tools.list_downloads.execute("1", {})).content[0].text;
		assert.match(r, /下载中 1 · 失败 1 · 已完成 1/);
		assert.match(r, /第 1 节 · 视频 · 下载中 42%/);
		assert.match(r, /网络中断/);
		assert.doesNotMatch(r, /第 3 节/);
		assert.doesNotMatch((await tools.list_downloads.execute("2", { state: "all", course_id: "c1" })).content[0].text, /第 3 节/);
	} finally {
		await done();
	}
});

test("open_page needs the id its target names", async () => {
	const { tools, done } = await setup();
	try {
		const sync = await tools.open_page.execute("sync", { target: "settings", section: "sync" });
        assert.deepEqual(sync.details.result.app_op, { op: "open", target: "settings", section: "sync" });
        await assert.rejects(tools.open_page.execute("1", { target: "lecture" }), /lecture_id/);
		const r = await tools.open_page.execute("2", { target: "lecture", lecture_id: "l1", t: 90 });
		assert.deepEqual(r.details.result.app_op, { op: "open", target: "lecture", lecture_id: "l1", t: 90 });
	} finally {
		await done();
	}
});

test("workspace tools disclose irreversible writes and preserve later card moves", async () => {
	const conv = {course_id:"c1", context:{lecture_id:"l1", study_canvas:"yes"}, lastUser:"新建文件夹，将笔记添加到画布，打开复习讲义，移动卡片"};
	const card = {id:"card",title:"笔记",x:10,y:20};
	const note = {id:"note",title:"笔记",course_id:"c1",lecture_id:"l1"};
	const {tools,bot,calls,deps,done}=await setup({conv, daemon:{
		"GET /api/lectures/l1":{lecture:{id:"l1",canvasId:"lec:l1",course_id:"c1"}},
		"GET /api/canvases/lec%3Al1/document":{objects:[card],base_hash:"current"},
		"GET /api/notes/note":note,
		"GET /api/courses/c1/lectures":{course:{id:"c1",title:"课程"},lectures:[{id:"l1",course_id:"c1"}]},
	}});
	try {
		for (const [name,args] of [["create_course_folder",{name:"习题"}],["pin_course_note",{note_id:"note",lecture_id:"l1"}]]) {
			const result=await tools[name].execute("1",args);
			assert.equal(result.details.proposal.state,"pending");
			assert.match(result.details.proposal.lines.join(" "),/无法.*撤销/);
		}
		assert.ok(calls.every(call=>call.method==="GET"));
		const result=await tools.canvas_control.execute("2",{action:"move",card_id:"card",x:30,y:40});
		const undo=bot.proposal(result.details.app.proposal_id).undo;
		await assert.rejects(runOp(undo,deps),/位置已变化/);
		Object.assign(card,{x:30,y:40});
		const reverse=(await runOp(undo,deps)).app_op;
		assert.deepEqual([reverse.x,reverse.y,reverse.base_hash],[10,20,"current"]);
	} finally {await done();}
});

for (const [kind, type, label, field, legacy] of [
	["quiz", "new_quiz", "练习", "quiz", ["POST", "/api/quizzes"]],
	["note", "save_note", "笔记", "note", ["PUT", "/api/notes"]],
	["schedule", "new_schedule", "日程", "item", ["POST", "/api/schedule"]],
]) {
	test(`new ${kind} cards recover a failed result write without creating a second copy`, async (t) => {
		const { bot, deps, dir, done } = await setup({ approval: "ask" });
		t.after(done);
		const { id } = await bot.propose({ kind, title: label, op: { type, receipt: true, [field]: { title: "复习" } } });
		let created = false;
		let restore;
		deps.api = async (method, path) => {
			assert.equal(path, `/api/creation-operations/${kind}/${id}`);
			if (method === "GET") return { created };
			if (!created) {
				created = true;
				restore = await blockProposalFile(bot);
			}
			return kind === "schedule"
				? { item: { id: "same-resource" }, duplicate: true }
				: { id: "same-resource" };
		};
		await assert.rejects(applyOperationProposal(id, deps));
		assert.equal(bot.proposal(id).state, "pending");
		await restore();
		const restarted = new Bot(dir);
		await restarted.load();
		deps.bot = restarted;
		const settled = kind === "schedule" ? "这张日程卡已处理" : `${label}已经保存过`;
		await assert.rejects(dismissOperationProposal(id, deps), new RegExp(settled));
		assert.equal((await applyOperationProposal(id, deps)).result[field].id, "same-resource");
		const oldCard = { type, [field]: { title: "以前的资料" } };
		await runOp(oldCard, { api: async (method, path) => assert.deepEqual([method, path], legacy) });

		const unavailable = await restarted.propose({ kind, title: "场景", op: { type, receipt: true, [field]: { title: "复习" } } });
		const dismissible = await restarted.propose({ kind, title: "已移除", op: { type, receipt: true, [field]: { title: "复习" } } });
		const closed = await dismissOperationProposal(dismissible.id, {
			...deps, api: async (method, path) => {
				assert.deepEqual([method, path], ["GET", `/api/creation-operations/${kind}/${dismissible.id}`]);
				throw Object.assign(new Error("原资料已移除"), { status: 410 });
			},
		});
		assert.equal(closed.state, "dismissed");
		await assert.rejects(applyOperationProposal(unavailable.id, {
			...deps, api: async (method, path) => {
				assert.deepEqual([method, path], ["POST", `/api/creation-operations/${kind}/${unavailable.id}`]);
				throw Object.assign(new Error("练习已删除"), { status: 410 });
			},
		}), { status: 410 });
		assert.equal(restarted.proposal(unavailable.id).state, "failed");
	});
}

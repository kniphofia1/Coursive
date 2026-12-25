// Scheduled assistant tasks (docs/specs/0003-scheduled-agent-tasks.md).
// Tasks run only while the app (and so this host) is running.
import { replaceFile } from "./atomic-file.mjs";
import { commitTaskIndex } from "./daemon.mjs";
import { createSerialQueue } from "./serial-queue.mjs";
import { parseStoredJSON, readStoredBytes } from "./stored-json.mjs";
import { createHash, randomBytes } from "node:crypto";
import { chmod, lstat, readFile } from "node:fs/promises";
import { join } from "node:path";

const bad = (message) => Object.assign(new Error(message), { status: 400 });
const taskSchema = "coursive/tasks@1";
const taskRevision = (bytes) => bytes === null ? null : createHash("sha256").update(bytes).digest("hex");
const proposalTaskPrefix = "proposal-";
const proposalTaskId = (id) => proposalTaskPrefix + id;

export const CATCH_UP_MS = 12 * 3600_000;
// Without catch-up a run still starts if the check comes a little late.
export const LATE_MS = 5 * 60_000;
export const RUNS_KEPT = 50;

// Recognized historical grant names. Loading a task discards these grants.
export const TASK_WRITES = { notes: "保存笔记与大纲", schedule: "标记与修改日程", quiz: "创建练习" };

const pad = (n) => String(n).padStart(2, "0");
const at = (day, time) => {
	const [h, m] = time.split(":").map(Number);
	return new Date(day.getFullYear(), day.getMonth(), day.getDate(), h, m);
};
// 1 = Monday … 7 = Sunday
const isoDay = (d) => d.getDay() || 7;

/** Validates input for a new task or a change to one; returns the stored shape. */
export function validateTask(input, old = {}) {
	const t = { ...old, ...input };
	const name = String(t.name ?? "").trim();
	const prompt = String(t.prompt ?? "").trim();
	if (!name || name.length > 40) throw bad("名称不能为空，最多 40 字");
	if (!prompt || prompt.length > 4000) throw bad("任务内容不能为空，最多 4000 字");
	const s = t.schedule ?? {};
	let schedule;
	const time = String(s.time ?? "");
	const validTime = /^([01]\d|2[0-3]):[0-5]\d$/.test(time);
	switch (s.type) {
		case "daily":
			if (!validTime) throw bad("时间格式应为 HH:MM");
			schedule = { type: "daily", time };
			break;
		case "weekly": {
			if (s.days != null && !Array.isArray(s.days)) throw bad("days 应为 1–7 的数组（周一到周日）");
			const days = [...new Set((s.days ?? []).map(Number))].filter((d) => Number.isInteger(d) && d >= 1 && d <= 7).sort();
			if (!validTime) throw bad("时间格式应为 HH:MM");
			if (!days.length) throw bad("每周任务至少选一天");
			schedule = { type: "weekly", days, time };
			break;
		}
		case "once": {
			const m = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})$/.exec(String(s.at ?? ""));
			if (!m) throw bad("一次性任务的时间格式应为 YYYY-MM-DDTHH:MM");
			const when = new Date(+m[1], +m[2] - 1, +m[3], +m[4], +m[5]);
			// Date rolls overflow over (02-30 → 03-02); the parts must survive as typed.
			const parts = [when.getFullYear(), when.getMonth() + 1, when.getDate(), when.getHours(), when.getMinutes()];
			if (parts.some((v, i) => v !== +m[i + 1])) throw bad("时间无效");
			if (s.at !== old.schedule?.at && when <= new Date()) throw bad("一次性任务的时间需要在将来");
			schedule = { type: "once", at: s.at };
			break;
		}
		default:
			throw bad("schedule.type 应为 daily、weekly 或 once");
	}
	const budget = t.budget_usd === undefined ? 0.2 : Number(t.budget_usd);
	if (!(budget >= 0.01 && budget <= 5)) throw bad("单次费用上限应在 $0.01–$5 之间");
	const writes = input.writes === undefined ? [] : input.writes;
	if (!Array.isArray(writes) || writes.length) throw bad("定时任务只读，writes 必须为空数组");
	return {
		id: old.id ?? `${new Date().toLocaleDateString("sv-SE").replaceAll("-", "")}-${randomBytes(4).toString("hex")}`,
		name,
		prompt,
		schedule,
		enabled: t.enabled !== false,
		budget_usd: Math.round(budget * 100) / 100,
		writes: [],
		catch_up: t.catch_up !== false,
		created_at: old.created_at ?? Date.now(),
		// The scheduled time last handled (ran or skipped), so a time runs once.
		handled: old.handled ?? 0,
	};
}

/** The latest scheduled time at or before now, or null. */
export function prevRun(schedule, now) {
	if (schedule.type === "once") {
		const [d, time] = schedule.at.split("T");
		const [y, mo, da] = d.split("-").map(Number);
		const t = at(new Date(y, mo - 1, da), time);
		return t <= now ? t : null;
	}
	for (let i = 0; i <= 7; i++) {
		const day = new Date(now.getFullYear(), now.getMonth(), now.getDate() - i);
		const t = at(day, schedule.time);
		if (t > now) continue;
		if (schedule.type === "daily" || schedule.days.includes(isoDay(day))) return t;
	}
	return null;
}

/** The next scheduled time after now, or null. */
export function nextRun(schedule, now) {
	if (schedule.type === "once") {
		const t = prevRun(schedule, new Date(8.64e15));
		return t > now ? t : null;
	}
	for (let i = 0; i <= 7; i++) {
		const day = new Date(now.getFullYear(), now.getMonth(), now.getDate() + i);
		const t = at(day, schedule.time);
		if (t <= now) continue;
		if (schedule.type === "daily" || schedule.days.includes(isoDay(day))) return t;
	}
	return null;
}

/**
 * What to do about a task at `now`: "run", "skip" (missed beyond the window)
 * or null, with the scheduled time concerned.
 */
export function due(task, now) {
	if (!task.enabled) return null;
	const t = prevRun(task.schedule, now);
	if (!t || t.getTime() <= task.handled) return null;
	const late = now - t;
	return { action: late <= (task.catch_up ? CATCH_UP_MS : LATE_MS) ? "run" : "skip", scheduled: t.getTime() };
}

// Tasks and run history hold the user's prompts and assistant summaries.
const PRIVATE = 0o600;
async function keepPrivate(path) {
	try {
		// Never chmod an obstruction or follow a link during the legacy upgrade.
		const info = await lstat(path);
		if (info.isFile() && (info.mode & 0o777) !== PRIVATE) await chmod(path, PRIVATE);
	} catch (error) {
		// New stores have neither file yet.
		if (error.code !== "ENOENT") throw error;
	}
}

function retainRecentRuns(runs) {
	const ids = new Set();
	const unique = runs.filter((run) => {
		if (!run.run_id) return true;
		if (ids.has(run.run_id)) return false;
		ids.add(run.run_id);
		return true;
	});
	// Sync appends remote lines after local ones, regardless of when they ran.
	const finishTime = (run) => Number.isFinite(run.finished) ? run.finished : 0;
	unique.sort((a, b) => finishTime(a) - finishTime(b));
	const count = new Map();
	const recent = [];
	for (let i = unique.length - 1; i >= 0; i--) {
		const run = unique[i];
		const seen = count.get(run.task_id) ?? 0;
		if (seen >= RUNS_KEPT) continue;
		count.set(run.task_id, seen + 1);
		recent.push(run);
	}
	return recent.reverse();
}

export const fmtStamp = (ms) => {
	const d = new Date(ms);
	return `${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}`;
};

/**
 * Keeps tasks and their run history, decides what is due, and runs one task
 * at a time through `runner(task, signal) → {status, session_id, cost, summary}`.
 */
export class TaskScheduler {
	#change = createSerialQueue();
	#history = createSerialQueue();
	#pendingRuns = [];
	#revision;
	#document = { tasks: [] };

	constructor(dir, runner, { now = () => new Date(), notify = () => {}, commit = commitTaskIndex } = {}) {
		this.file = join(dir, "tasks.json");
		this.runsFile = join(dir, "tasks-runs.jsonl");
		this.runner = runner;
		this.now = now;
		this.notify = notify;
		this.commit = commit;
		this.tasks = [];
		this.queue = []; // {task_id, scheduled, manual}
		this.running = null; // {task_id, run_id, ac, started}
		this.runs = [];
	}

	async load() {
		// A damaged snapshot must not stop the assistant from starting. Reads
		// and task changes report it until the file can be opened again.
		await this.refresh().catch(() => {});
		// Files written before modes were set.
		await keepPrivate(this.file);
		await this.#history(async () => {
			await keepPrivate(this.runsFile);
			try {
				this.runs = retainRecentRuns([...await this.#readHistory(), ...this.#pendingRuns]);
			} catch {
				// A temporarily unavailable file does not discard the last readable history.
			}
		});
	}

	refresh() {
		return this.#withTasks(() => {});
	}

	#withTasks(run) {
		return this.#change(async () => {
			await this.#refreshTasks();
			return run();
		});
	}

	async #refreshTasks() {
		const bytes = await readStoredBytes(this.file);
		const revision = taskRevision(bytes);
		if (revision === this.#revision) return;
		const document = parseStoredJSON(this.file, bytes, { tasks: [] });
		if ((document.schema !== undefined && document.schema !== taskSchema) || !Array.isArray(document.tasks)) {
			throw new Error("定时任务清单格式无效");
		}
		const removed = document.removed_proposal_tasks;
		if (removed !== undefined && (!Array.isArray(removed) || removed.some((id) =>
			typeof id !== "string" || !id.startsWith(proposalTaskPrefix)
		))) {
			throw new Error("定时任务清单中的删除记录无效");
		}
		const ids = new Map();
		for (const task of document.tasks) {
			if (typeof task?.id !== "string" || !task.id || ids.has(task.id)) {
				throw new Error("定时任务清单含有无效或重复的任务标识");
			}
			if ((task.enabled !== undefined && typeof task.enabled !== "boolean") ||
				(task.catch_up !== undefined && typeof task.catch_up !== "boolean") ||
				(task.handled !== undefined && (!Number.isSafeInteger(task.handled) || task.handled < 0))) {
				throw new Error("定时任务清单含有无效的调度状态");
			}
			if (task.writes !== undefined && (!Array.isArray(task.writes) ||
				task.writes.some(kind => !Object.hasOwn(TASK_WRITES, kind)))) {
				throw new Error("定时任务清单含有无效的历史权限");
			}
			task.writes = [];
			validateTask(task, task);
			ids.set(task.id, task);
		}
		for (const old of this.tasks) {
			const current = ids.get(old.id);
			if (!current || (old.enabled && current.enabled === false)) this.#cancel(old.id);
		}
		this.#revision = revision;
		this.#document = document;
		this.tasks = document.tasks;
	}

	async #readHistory() {
		let text;
		try {
			text = await readFile(this.runsFile, "utf8");
		} catch (error) {
			if (error.code === "ENOENT") return [];
			throw error;
		}
		const runs = [];
		for (const line of text.split("\n")) {
			if (!line.trim()) continue;
			try {
				const run = JSON.parse(line);
				if (typeof run?.task_id === "string" && run.task_id) runs.push(run);
			} catch {
				// Earlier writers could leave a partial line. Keep the other records.
			}
		}
		return runs;
	}

	async #publish(tasks, changes) {
		const document = { ...this.#document, ...changes, schema: taskSchema, tasks };
		const content = JSON.stringify(document, null, 1);
		await this.commit(this.#revision, content);
		this.#revision = taskRevision(content);
		this.#document = document;
		this.tasks = tasks;
	}

	get(id) {
		const t = this.tasks.find((x) => x.id === id);
		if (!t) throw Object.assign(new Error("任务不存在"), { status: 404 });
		return t;
	}

	view(t) {
		const runs = this.runs.filter((r) => r.task_id === t.id);
		const next = t.enabled ? nextRun(t.schedule, this.now()) : null;
		const state = this.running?.task_id === t.id ? "running" : this.queue.some((q) => q.task_id === t.id) ? "queued" : "idle";
		const { handled: _, ...rest } = t;
		return { ...rest, next_run: next?.getTime() ?? null, last_run: runs.at(-1) ?? null, state };
	}

	list() {
		return this.tasks.map((t) => this.view(t));
	}

	create(input, { proposalId, recordedTaskId } = {}) {
		return this.#withTasks(async () => {
			const id = recordedTaskId ?? (proposalId ? proposalTaskId(proposalId) : undefined);
			if (id) {
				const existing = this.tasks.find((task) => task.id === id);
				if (existing) return this.view(existing);
				if (recordedTaskId || this.#document.removed_proposal_tasks?.includes(id)) {
					throw Object.assign(new Error("这张操作卡创建的任务已被删除，可以忽略此卡"), { status: 410 });
				}
			}
			const t = validateTask(input, { id });
			// Times before creation never run.
			t.handled = prevRun(t.schedule, this.now())?.getTime() ?? 0;
			await this.#publish([...this.tasks, t]);
			return this.view(t);
		});
	}

	hasTaskForProposal(proposalId, recordedTaskId) {
		const id = recordedTaskId ?? proposalTaskId(proposalId);
		return this.#withTasks(() => this.tasks.some((task) => task.id === id));
	}

	update(id, input) {
		return this.#withTasks(async () => {
			const old = this.get(id);
			const t = { ...old, ...validateTask(input, old) };
			if (JSON.stringify(t.schedule) !== JSON.stringify(old.schedule)) {
				t.handled = prevRun(t.schedule, this.now())?.getTime() ?? 0;
			}
			await this.#publish(this.tasks.map((task) => task.id === id ? t : task));
			if (!t.enabled) this.#cancel(id);
			return this.view(t);
		});
	}

	remove(id, { missingOk = false } = {}) {
		return this.#withTasks(async () => {
			if (missingOk && !this.tasks.some((task) => task.id === id)) return;
			this.get(id);
			const tasks = this.tasks.filter((task) => task.id !== id);
			const removed = this.#document.removed_proposal_tasks ?? [];
			const changes = id.startsWith(proposalTaskPrefix) && !removed.includes(id)
				? { removed_proposal_tasks: [...removed, id] }
				: undefined;
			await this.#publish(tasks, changes);
			this.#cancel(id);
		});
	}

	/** Drops a pending run and aborts a running one. */
	#cancel(id) {
		this.queue = this.queue.filter((q) => q.task_id !== id);
		if (this.running?.task_id === id) {
			this.running.cancelled = true;
			this.running.ac.abort();
		}
	}

	runNow(id) {
		return this.#withTasks(() => {
			const t = this.get(id);
			if (this.#hasActiveRun(id)) throw Object.assign(new Error("这个任务已在运行或排队"), { status: 409 });
			this.queue.push({ task_id: t.id, scheduled: this.now().getTime(), manual: true });
			this.#pump();
			return this.view(t);
		});
	}

	#hasActiveRun(id) {
		return this.running?.task_id === id || this.queue.some((q) => q.task_id === id);
	}

	runsOf(id) {
		return this.runs.filter((r) => r.task_id === id).reverse();
	}

	/** Runs of every task, newest first, optionally of one status. */
	allRuns({ status, limit = 100 } = {}) {
		const out = [];
		for (let i = this.runs.length - 1; i >= 0 && out.length < limit; i--) {
			const r = this.runs[i];
			if (status && r.status !== status) continue;
			const t = this.tasks.find((x) => x.id === r.task_id);
			// Runs outlive a deleted task; older records carry no name.
			out.push({ ...r, name: t?.name ?? r.name ?? null, deleted: !t });
		}
		return out;
	}

	/** Checks for due tasks; called every 30 s. */
	tick() {
		return this.#withTasks(async () => {
			const now = this.now();
			const queued = [];
			const skipped = [];
			const tasks = this.tasks.map((task) => {
				if (this.#hasActiveRun(task.id)) return task;
				const decision = due(task, now);
				if (!decision) return task;
				const { action, scheduled } = decision;
				if (action === "run") {
					queued.push({ task_id: task.id, scheduled });
				} else {
					skipped.push({
						task_id: task.id, name: task.name, run_id: newRunId(),
						started: now.getTime(), finished: now.getTime(), status: "skipped", cost: 0,
						summary: `错过了 ${fmtStamp(scheduled)} 的运行（应用当时未运行）`,
					});
				}
				return { ...task, handled: scheduled };
			});
			try {
				// Publish handled times before admitting new work. A failed
				// commit leaves these slots eligible on the next check.
				if (queued.length || skipped.length) await this.#publish(tasks);
				this.queue.push(...queued);
				for (const rec of skipped) {
					await this.record(rec).catch((e) => console.error(`skipped run not recorded: ${e?.message ?? e}`));
				}
			} finally {
				this.#pump();
			}
		});
	}

	#pump() {
		if (this.running || !this.queue.length) return;
		const q = this.queue.shift();
		const task = this.tasks.find((t) => t.id === q.task_id);
		if (!task) return this.#pump();
		const run = { task_id: task.id, run_id: newRunId(), started: this.now().getTime(), ac: new AbortController() };
		this.running = run;
		this.notify({ phase: "started", task_id: task.id, name: task.name, run_id: run.run_id });
		(async () => {
			let r;
			try {
				r = await this.runner(task, run.ac.signal);
			} catch (e) {
				r = { status: "error", summary: String(e?.message ?? e) };
			}
			if (run.cancelled) r = { ...r, status: "aborted", summary: "任务被停用或删除，已中止" };
			const rec = {
				task_id: task.id,
				name: task.name,
				run_id: run.run_id,
				started: run.started,
				finished: this.now().getTime(),
				status: r.status ?? "ok",
				session_id: r.session_id ?? null,
				cost: r.cost ?? 0,
				summary: String(r.summary ?? "").slice(0, 300),
				manual: q.manual ?? false,
			};
			try {
				await this.record(rec);
			} catch (e) {
				console.error(`task run not recorded: ${e?.message ?? e}`);
			} finally {
				// A failed write must not leave the queue stuck behind this run.
				await this.#change(async () => {
					this.running = null;
					this.notify({ phase: "finished", ...rec });
					if (this.queue.length) {
						try {
							await this.#refreshTasks();
						} catch {
							// Leave admitted tasks queued until a readable snapshot returns.
							return;
						}
					}
					this.#pump();
				});
			}
		})();
	}

	record(rec) {
		return this.#history(async () => {
			this.#pendingRuns = retainRecentRuns([...this.#pendingRuns, rec]);
			await replaceFile(this.runsFile, async () => {
				let saved;
				try {
					// Sync may have added records since the last local write.
					saved = await this.#readHistory();
				} catch (error) {
					this.runs = retainRecentRuns([...this.runs, rec]);
					throw error;
				}
				this.runs = retainRecentRuns([...saved, ...this.#pendingRuns]);
				return this.runs.map((run) => JSON.stringify(run)).join("\n") + "\n";
			}, PRIVATE);
			this.#pendingRuns = [];
		});
	}
}

const newRunId = () => randomBytes(6).toString("hex");

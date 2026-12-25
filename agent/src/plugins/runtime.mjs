import { readStoredJSON } from "../stored-json.mjs";
import { replaceFile } from "../atomic-file.mjs";
import { spawn as spawnProcess } from "node:child_process";
import { mkdir, readFile } from "node:fs/promises";
import { isAbsolute, join, relative, resolve } from "node:path";
import { PERMISSIONS, bad, NAME, MAX_VIEW_BYTES, actionScope, checkNotTimedOut, taskScope, toolCourse, checkNotInTask, READ_ONLY, DAEMON_ROUTES, daemonRoute } from "./policy.mjs";

export async function runEffects(rec) {
	for (const dispose of rec.effects.splice(0).reverse()) {
		try {
			await dispose();
		} catch (e) {
			console.error(`plugin ${rec.manifest?.id} cleanup: ${e.message}`);
		}
	}
}

/** Pi's ExtensionAPI for the load-time dry run: records tools, ignores the rest. */
export function stubPi() {
	const api = { registerTool() {}, on: () => () => {} };
	return new Proxy(api, { get: (t, p) => (p in t ? t[p] : () => {}) });
}

export class RuntimeAPI {
	constructor(host) { this.host = host; }
	// A course extension gets the original grant intersected with its course.
	// Resolve lecture membership from the host, never from plugin arguments.
	courseApi(rec, course, spaceId) {
		const installation = this.host.state.plugins[rec.manifest.id];
		const allowed = () => this.host.loaded.get(rec.manifest.id) === rec && !rec.error &&
			this.host.state.plugins[rec.manifest.id] === installation && installation?.enabled &&
			rec.manifest.permissions.includes("library.read") && installation.granted.includes("library.read");
		// Only the filtering closure receives this transport. Activation and
		// registration retain a handle that cannot call course routes.
		const daemon = this.host.coursiveApi(rec, course).daemon;
		const lectures = `/api/courses/${encodeURIComponent(course)}/lectures`;
		const scoped = (method) => async (path, body) => {
			if (!allowed() || !daemonRoute(method, path, course)) throw bad("课程权限不足", 403);
			const route = path.split("?")[0];
			if (route === "/api/courses") {
				const rows = await daemon.get(route);
				return rows.filter(row => row.id === course);
			}
			if (route === lectures) return daemon.get(route);
			const match = /^\/api\/lectures\/([^/]+)/.exec(route);
			if (!match || !(await daemon.get(lectures)).lectures.some(row => row.id === decodeURIComponent(match[1])) ||
				!allowed()) throw bad("超出课程范围", 403);
			return daemon[method.toLowerCase()](path, body);
		};
		return Object.freeze({
			...rec.coursive,
			get currentCourseId() { if (allowed()) return course; },
			get courseId() { if (allowed()) return course; },
			get spaceId() { if (allowed()) return spaceId; },
			daemon: Object.freeze(Object.fromEntries(Object.keys(DAEMON_ROUTES).map(method => [method.toLowerCase(), scoped(method)]))),
		});
	}

	wrapPi(pi, rec, record, conversation) {
		const id = rec.manifest.id;
		const host = this.host;
		const registered = new Set();
		const blocked = new Set(["registerProvider", "unregisterProvider", "registerVirtualModel", "registerMcpServer", "unregisterMcpServer", "setModel", "setThinkingLevel", "setActiveTools"]);
		return new Proxy(pi, {
			get(target, prop) {
				if (prop === "registerTool") {
					return (def) => {
						if (!NAME.test(def?.name ?? "")) throw new Error(`工具名 ${def?.name} 无效`);
						if (typeof def.execute !== "function" || typeof def.parameters !== "object" || !def.parameters) throw new Error(`工具 ${def.name} 需要 parameters 和 execute`);
						const name = `${id}__${def.name}`;
						if (registered.has(name)) throw new Error(`重复注册工具 ${def.name}`);
						registered.add(name);
						const label = String(def.label ?? def.name).slice(0, 24);
						if (record) rec.tools.push({ name, label, description: String(def.description ?? "") });
						return target.registerTool({
							...def,
							name,
							label,
							exposure: "deferred",
							namespace: { name: id, description: rec.manifest.title },
							execute: host.guardedExecute(rec, name, def.execute, conversation),
						});
					};
				}
				if (blocked.has(prop)) {
					return () => {
						throw new Error(`插件不能调用 ${String(prop)}`);
					};
				}
				const v = Reflect.get(target, prop);
				return typeof v === "function" ? v.bind(target) : v;
			},
		});
	}

	/**
	 * Runs a plugin tool under the calling conversation's budget and result cap.
	 * Scheduled task runs (conv.writes set) only get plugins with read-only
	 * permissions, and their tools cannot write the plugin's storage.
	 */
	guardedExecute(rec, name, execute, conversation) {
		return async (callId, params, signal, onUpdate, ctx) => {
			const conv = this.host.convOf(ctx?.sessionManager?.getSessionId?.());
			if ((conv?.writes || conv?.replaying) && rec.manifest.permissions.some((p) => !READ_ONLY.has(p))) {
				throw new Error(`定时任务里不能使用会写入或连接外部的插件工具 ${name}。不要再尝试，把结果写在总结里。`);
			}
			const tool = { name, execute: conv?.writes ? (...a) => taskScope.run(true, () => execute(...a)) : execute };
			const active = conv ?? conversation;
			const scope = active?.kind === "course" ? active.course_id : null;
			return toolCourse.run(scope, () =>
				(conv ? this.host.guard(conv, tool) : tool).execute(callId, params, signal, onUpdate, ctx));
		};
	}

	coursiveApi(rec, course) {
		const m = rec.manifest;
		const id = m.id;
		const host = this.host;
		const granted = () => host.state.plugins[id]?.granted ?? [];
		const need = (p) => {
			if (p === "library.read" || p === "library.write") {
				const active = toolCourse.getStore();
				if (active !== undefined && (active ?? null) !== (course ?? null)) throw bad("超出课程范围", 403);
			}
			if (host.state.plugins[id] !== installation || !installation?.enabled || host.loaded.get(id) !== rec || rec.error || !m.permissions.includes(p) || !granted().includes(p)) throw new Error(`插件 ${m.title} 没有「${PERMISSIONS[p]}」权限`);
		};
		const settings = () => host.state.plugins[id]?.settings ?? {};
		const dataDir = join(host.root, "data", id);
		const storageFile = join(dataDir, "storage.json");
		const installation = host.state.plugins[id];
		const checkStorageWrite = () => {
			checkNotTimedOut();
			checkNotInTask();
			if (host.state.plugins[id] !== installation || !installation) throw bad("插件未安装", 404);
		};
		const ports = () => {
			const out = new Set();
			for (const [k, p] of Object.entries(m.settings.properties)) {
				const v = settings()[k];
				if (p.format === "port" && Number.isInteger(v)) out.add(v);
				if (p.items?.format === "port" && Array.isArray(v)) v.forEach((x) => out.add(x));
			}
			return out;
		};
		const write = (method) => (path, body) => {
			checkNotTimedOut();
			need("library.write");
			if (!daemonRoute(method, path, course)) throw new Error(`插件不能写入 ${method} ${path}`);
			return host.daemon(method, path, body);
		};
		return Object.freeze({
			id,
			version: m.version,
			settings,
			daemon: Object.freeze({
				get: (path) => {
					checkNotTimedOut();
					need("library.read");
					if (!daemonRoute("GET", path, course)) throw new Error(`插件不能读取 ${path}`);
					return host.daemon("GET", path);
				},
				post: write("POST"),
				put: write("PUT"),
				patch: write("PATCH"),
				delete: write("DELETE"),
			}),
			view(kind, data, text) {
				need("views");
				if (!m.views.includes(kind)) throw new Error(`插件没有声明视图 ${kind}`);
				if (Buffer.byteLength(JSON.stringify(data ?? null)) > MAX_VIEW_BYTES) throw new Error("视图数据过大");
				return { content: [{ type: "text", text: text ?? `已在界面中显示「${kind}」视图。` }], details: { view: { kind, version: 1, plugin: id, data } } };
			},
			action(name, handler) {
				if (!NAME.test(name) || typeof handler !== "function") throw new Error(`动作 ${name} 无效`);
				if (rec.actions.has(name)) throw new Error(`重复注册动作 ${name}`);
				rec.actions.set(name, handler);
			},
			effect(dispose) {
				if (typeof dispose === "function") rec.effects.push(dispose);
			},
			storage: Object.freeze({
				dir: async () => (checkStorageWrite(), await mkdir(dataDir, { recursive: true }), dataDir),
				get: async (key) => {
					try {
						const entries = JSON.parse(await readFile(storageFile, "utf8"));
						return Object.hasOwn(entries, key) ? entries[key] : undefined;
					} catch {
						return undefined;
					}
				},
				set: async (key, value) => {
					checkStorageWrite();
					await replaceFile(storageFile, async () => {
						checkStorageWrite();
						await mkdir(dataDir, { recursive: true });
						const entries = await readStoredJSON(storageFile, {});
						checkStorageWrite();
						return JSON.stringify({ ...entries, [key]: value });
					});
				},
			}),
			async workspace(name) {
				need("workspace");
				if (!/^[\w.-]{1,64}$/.test(name) || name.startsWith(".")) throw new Error("工作目录名无效");
				const dir = join(host.libraryRoot, "workspaces", id, name);
				await mkdir(dir, { recursive: true });
				return dir;
			},
			folder(key) {
				need("folder");
				const p = m.settings.properties[key];
				const v = settings()[key];
				if (p?.format !== "path" || typeof v !== "string" || !isAbsolute(v)) throw new Error("请先在插件设置中选择文件夹");
				return v;
			},
			/** Resolves `rel` inside `base`, refusing escapes. */
			inside(base, rel) {
				const p = resolve(base, rel);
				const r = relative(base, p);
				if (r.startsWith("..") || isAbsolute(r)) throw new Error("路径超出允许的目录");
				return p;
			},
			spawn(command, args = [], opts = {}) {
				checkNotTimedOut();
				need("exec");
				if (!m.exec.includes(command) || !Array.isArray(installation.exec) || !installation.exec.includes(command)) throw new Error(`插件没有声明命令 ${command}`);
				const child = spawnProcess(command, args, { cwd: opts.cwd, env: { ...process.env, COURSIVE_TOKEN: "", ...(opts.env ?? {}) }, stdio: opts.stdio ?? "pipe", shell: false });
				rec.effects.push(() => child.exitCode === null && child.kill());
				return child;
			},
			async fetch(url, init) {
				checkNotTimedOut();
				const u = new URL(url);
				const local = ["127.0.0.1", "localhost", "[::1]"].includes(u.hostname);
				if (local) {
					need("localhost");
					if (!ports().has(Number(u.port))) throw new Error(`插件设置中没有端口 ${u.port}`);
				} else {
					need("network");
					if (!m.hosts.includes(u.hostname) || !Array.isArray(installation.hosts) || !installation.hosts.includes(u.hostname)) throw new Error(`插件没有声明域名 ${u.hostname}`);
				}
				const action = actionScope.getStore();
				const signal = init?.signal ?? AbortSignal.timeout(30_000);
				return fetch(u, { ...init, redirect: "error", signal: action ? AbortSignal.any([signal, action]) : signal });
			},
			notify(text) {
				checkNotTimedOut();
				host.notify({ plugin: id, kind: "notify", text: String(text).slice(0, 200) });
			},
			emit(data) {
				checkNotTimedOut();
				host.notify({ plugin: id, kind: "update", data });
			},
			/** Small public state the app shows, e.g. {active: true} for a composer mode. */
			status(value) {
				checkNotTimedOut();
				if (Buffer.byteLength(JSON.stringify(value ?? null)) > 4096) throw new Error("状态过大");
				rec.status = value ?? null;
				host.notify({ plugin: id, kind: "status", status: rec.status });
			},
		});
	}

}

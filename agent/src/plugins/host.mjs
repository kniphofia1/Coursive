import { readStoredJSON } from "../stored-json.mjs";
import { replaceFile, settleFileWrites } from "../atomic-file.mjs";
import { randomBytes } from "node:crypto";
import { existsSync } from "node:fs";
import { chmod, lstat, mkdir, readdir, readFile, rename, rm } from "node:fs/promises";
import { join, sep } from "node:path";
import { loadPluginModule } from "../plugin-module.mjs";
import { PERMISSIONS, CATEGORIES, bad, PRIVATE, ID, ACTION_TIMEOUT_MS, MAX_PLAYBOOK } from "./policy.mjs";
import { list, applySettings, validateManifest, publicManifest } from "./manifest.mjs";
import { packageIndex, verifyFiles, missingGrants, approval, checkVersion, matchesInstallation, webIndex, readSkills } from "./assets.mjs";
import { execFileP, CatalogService } from "./catalog.mjs";
import { PluginActions } from "./actions.mjs";
import { runEffects, stubPi, RuntimeAPI } from "./runtime.mjs";

/**
 * Owns installed plugins: state in plugins.json, packages, catalogs, and the
 * loaded runtime (one Pi resource loader per generation of enabled plugins).
 */
export class PluginHost {
	#stateReady = false;

	/**
	 * @param {object} o
	 * @param {string} o.dataDir agent data directory
	 * @param {string} o.libraryRoot library root (workspaces live there)
	 * @param {string} o.bundledDir official plugins and catalog.json
	 * @param {(method: string, path: string, body?: any) => Promise<any>} o.daemon daemon client
	 * @param {(e: object) => void} [o.notify] plugin events for the app
	 * @param {(sessionId: string) => any} [o.convOf] conversation for a session id (tool guard)
	 * @param {(conv: any, tool: object) => object} [o.guard] wraps a tool with the turn budget
	 * @param {(method: string, path: string, body?: any) => Promise<any>} [o.hostDaemon] daemon client for host-only routes (index installs)
	 * @param {Function} [o.fetch] for user catalogs
	 * @param {Function} [o.inkInterest] report whether any active observer can receive ink
	 * @param {number} [o.actionTimeoutMs] how long an action may run
	 */
	constructor({ dataDir, libraryRoot, bundledDir, daemon, assist, hostDaemon = daemon, notify = () => {}, inkInterest = () => {}, convOf = () => null, guard = (_c, t) => t, fetch = globalThis.fetch, actionTimeoutMs = ACTION_TIMEOUT_MS }) {
		this.root = join(dataDir, "plugins");
		this.stateFile = join(dataDir, "plugins.json");
		this.libraryRoot = libraryRoot;
		this.bundledDir = bundledDir;
		this.daemon = daemon;
		this.hostDaemon = hostDaemon;
		this.assist = assist;
		this.notify = notify;
		this.inkInterest = inkInterest;
		this.convOf = convOf;
		this.guard = guard;
		this.fetch = fetch;
		this.actionTimeoutMs = actionTimeoutMs;
		this.state = { allow_third_party: false, plugins: {}, catalogs: [] };
		this.loaded = new Map(); // id → {manifest, dir, tools, actions, effects, error}
		this.staged = new Map(); // token → {dir, manifest, source, official, at}
		this.generation = 0;
	}

	async init() {
		// Plugin packages and storage are private to the user, like plugins.json.
		await mkdir(this.root, { recursive: true, mode: 0o700 });
		await chmod(this.root, 0o700);
		await mkdir(join(this.root, "pkgs"), { recursive: true });
		await mkdir(join(this.root, "data"), { recursive: true });
		await rm(join(this.root, "staging"), { recursive: true, force: true });
		this.#stateReady = false;
		const snapshot = await readStoredJSON(this.stateFile, {});
		const state = { allow_third_party: false, plugins: {}, catalogs: [], ...snapshot };
		if (!state.plugins || typeof state.plugins !== "object" || Array.isArray(state.plugins)
			|| !Array.isArray(state.catalogs) || typeof state.allow_third_party !== "boolean") {
			throw bad("助手状态文件格式无效：plugins.json");
		}
		await chmod(this.stateFile, PRIVATE).catch(error => {
			if (error.code !== "ENOENT") throw error;
		});
		this.state = state;
		this.#stateReady = true;
		await this.recoverPackages();
		await this.reload();
	}

	async save() {
		// Startup can continue without plugins. A failed load never authorizes replacing the snapshot.
		if (!this.#stateReady) throw bad("无法读取 plugins.json，请修复文件并重启助手。", 409);
		await replaceFile(this.stateFile, JSON.stringify({ schema: "coursive/plugins@1", ...this.state }, null, 1));
	}

	// ---- packages and catalogs ----

	// A crash can leave either side of the rename on disk. The committed
	// installation record decides which tree to keep, never the file dates.
	async recoverPackages(only) {
		const root = join(this.root, "pkgs");
		if (!(await lstat(root)).isDirectory()) throw bad("插件目录无效");
		for (const entry of await readdir(root, { withFileTypes: true })) {
			const match = /^([a-z][a-z0-9-]{1,31})\.old-[a-f0-9]{24}$/.exec(entry.name);
			if (!match || !entry.isDirectory() || (only && only !== match[1])) continue;
			const id = match[1], saved = this.state.plugins[id];
			if (!saved?.files || saved.source.startsWith("bundled:")) continue;
			const target = join(root, id), backup = join(root, entry.name);
			if (await matchesInstallation(target, saved.files)) {
				await rm(backup, { recursive: true });
			} else if (await matchesInstallation(backup, saved.files)) {
				const interrupted = target + ".old-" + randomBytes(12).toString("hex");
				if (existsSync(target)) {
					if (!(await lstat(target)).isDirectory()) continue;
					await rename(target, interrupted);
				}
				await rename(backup, target);
				if (await matchesInstallation(target, saved.files)) await rm(interrupted, { recursive: true, force: true });
			}
		}
	}

	dirOf(id) {
		if (!ID.test(id)) throw bad("插件目录无效");
		const s = this.state.plugins[id];
		if (!s?.source?.startsWith("bundled:")) return join(this.root, "pkgs", id);
		const name = s.source.slice(8);
		if (!ID.test(name)) throw bad("插件目录无效");
		return join(this.bundledDir, name);
	}

	async readManifest(dir) {
		let pkg;
		try {
			pkg = JSON.parse(await readFile(join(dir, "package.json"), "utf8"));
		} catch {
			throw bad("找不到插件的 package.json");
		}
		const m = validateManifest(pkg);
		if (m.agent && !existsSync(join(dir, m.agent))) throw bad(`找不到 agent 模块 ${m.agent}`);
		return m;
	}


	catalogService = new CatalogService(this);
	officialCatalog(...args) { return this.catalogService.officialCatalog(...args); }
	indexCatalog(...args) { return this.catalogService.indexCatalog(...args); }
	catalog(...args) { return this.catalogService.catalog(...args); }
	addCatalog(...args) { return this.catalogService.addCatalog(...args); }
	removeCatalog(...args) { return this.catalogService.removeCatalog(...args); }
	setAllowThirdParty(...args) { return this.catalogService.setAllowThirdParty(...args); }
	preview(...args) { return this.catalogService.preview(...args); }
	isOfficialId(...args) { return this.catalogService.isOfficialId(...args); }
	dropStaged(...args) { return this.catalogService.dropStaged(...args); }

	runtimeService = new RuntimeAPI(this);
	courseApi(...args) { return this.runtimeService.courseApi(...args); }
	wrapPi(...args) { return this.runtimeService.wrapPi(...args); }
	guardedExecute(...args) { return this.runtimeService.guardedExecute(...args); }
	coursiveApi(...args) { return this.runtimeService.coursiveApi(...args); }

	actionsService = new PluginActions(this);
	runAction(...args) { return this.actionsService.runAction(...args); }
	bridgeAction(...args) { return this.actionsService.bridgeAction(...args); }
	inkHandlers(...args) { return this.actionsService.inkHandlers(...args); }
	emitCardInk(...args) { return this.actionsService.emitCardInk(...args); }
	parsePage(...args) { return this.actionsService.parsePage(...args); }
	webPage(...args) { return this.actionsService.webPage(...args); }
	async confirm(token, added = []) {
		if (this.installing) throw bad("另一个插件正在安装", 409);
		const s = this.staged.get(token);
		if (!s) throw bad("安装预览已过期，请重新安装", 410);
		const { manifest, dir, source, official, web, files, old } = s;
		const id = manifest.id;
		if (!Array.isArray(added) || JSON.stringify(added) !== JSON.stringify(s.added)) throw bad("需要再次确认新增权限", 403);
		this.staged.delete(token);
		this.installing = true;
		const target = join(this.root, "pkgs", id);
		const backup = target + ".old-" + token;
		let saved = false, replaced = false, changed = false;
		try {
			if (old !== this.state.plugins[id] || (old && JSON.stringify(s.added) !== JSON.stringify(missingGrants(manifest, old)))) throw bad("安装状态已变更，请重新预览", 409);
			checkVersion(manifest, old);
			await this.recoverPackages(id);
			let installed = files;
			verifyFiles(files, await packageIndex(official ? join(this.bundledDir, source.slice(8)) : dir));
			if (!official) {
				const pkg = JSON.parse(await readFile(join(dir, "package.json"), "utf8"));
				if (Object.keys(pkg.dependencies ?? {}).length) {
					if (source.startsWith("index:")) throw bad("签名插件必须打包全部运行依赖");
					await execFileP("npm", ["install", "--omit=dev", "--ignore-scripts", "--no-bin-links", "--no-audit", "--no-fund"], { cwd: dir, timeout: 300_000 });
					installed = await packageIndex(dir);
					verifyFiles(files, Object.fromEntries(Object.entries(installed).filter(([path]) =>
						Object.hasOwn(files, path) || (!path.startsWith("node_modules/") && path !== "package-lock.json"))));
				}
				if (existsSync(target)) { await rename(target, backup); saved = true; }
				await rename(dir, target);
				replaced = true;
				verifyFiles(installed, await packageIndex(target));
			}
			this.state.plugins[id] = {
				source, version: manifest.version, official, enabled: true, ...approval(manifest, installed),
				settings: applySettings(manifest.settings, {}, old?.settings ?? {}),
				...(web ? { web } : {}),
				installed_at: old?.installed_at ?? Date.now(), updated_at: Date.now(),
			};
			changed = true;
			await this.reload();
			const view = await this.view(id);
			if (view.state !== "enabled") throw bad(view.error || "插件启动失败");
			await this.save();
			// Publication already committed. Leftover backups are handled by recoverPackages.
			if (saved) await rm(backup, { recursive: true, force: true }).catch(() => {});
			return view;
		} catch (e) {
			if (changed) {
				if (old) this.state.plugins[id] = old;
				else delete this.state.plugins[id];
			}
			if (replaced) await rm(target, { recursive: true, force: true });
			if (saved) await rename(backup, target);
			if (changed) { await this.reload(); await this.save(); }
			throw e;
		} finally {
			this.installing = false;
			// A staging cleanup error cannot replace the installation or rollback result.
			await rm(dir, { recursive: true, force: true }).catch(() => {});
		}
	}

	async update(id, { enabled, settings, grant } = {}) {
		if (this.installing) throw bad("插件正在安装", 409);
		const s = this.state.plugins[id];
		if (!s) throw bad("插件未安装", 404);
		const dir = this.dirOf(id);
		const m = await this.readManifest(dir);
		if (m.id !== id) throw bad("插件标识不匹配", 409);
		checkVersion(m, s);
		if (grant === true) {
			const files = await packageIndex(dir);
			const missing = missingGrants(m, s);
			if (missing.includes("network") || missing.includes("exec") || !s.files) throw bad("请重新预览并确认权限范围", 409);
			const expected = { ...s.files };
			if (!s.source.startsWith("index:")) {
				for (const path of Object.keys(s.web ?? {})) if (!Object.hasOwn(files, path)) delete expected[path];
			}
			verifyFiles(expected, files);
			const web = await webIndex(dir, m.web);
			Object.assign(s, approval(m, files), { version: m.version, web });
		} else if (settings !== undefined && !s.source.startsWith("bundled:")) {
			verifyFiles(s.files, await packageIndex(dir));
		}
		if (settings !== undefined) s.settings = applySettings(m.settings, settings, s.settings);
		if (enabled !== undefined) s.enabled = enabled === true;
		await this.save();
		await this.reload();
		return this.view(id);
	}

	async uninstall(id) {
		if (this.installing) throw bad("插件正在安装", 409);
		const s = this.state.plugins[id];
		if (!s) throw bad("插件未安装", 404);
		delete this.state.plugins[id];
		await this.save();
		await this.reload();
		if (!s.source.startsWith("bundled:")) await rm(join(this.root, "pkgs", id), { recursive: true, force: true });
		const dataDir = join(this.root, "data", id);
		await settleFileWrites(join(dataDir, "storage.json"));
		await rm(dataDir, { recursive: true, force: true });
	}

	// ---- runtime ----

	/** Installed plugins with their state for the app. */
	async list() {
		const out = [];
		for (const id of Object.keys(this.state.plugins)) out.push(await this.view(id));
		return out;
	}

	async view(id) {
		const s = this.state.plugins[id];
		const l = this.loaded.get(id);
		let manifest = l?.manifest;
		let error = l?.error ?? null;
		if (!manifest) {
			try {
				manifest = await this.readManifest(this.dirOf(id));
			} catch (e) {
				error = e.message;
			}
		}
		const missing = manifest ? missingGrants(manifest, s) : [];
		return {
			...(manifest ? publicManifest(manifest) : { id, title: id, summary: "", icon: "extension", permissions: [], contributes: {} }),
			version: manifest?.version ?? s.version,
			source: s.source,
			official: s.official,
			enabled: s.enabled,
			settings_values: s.settings,
			state: !s.enabled ? "disabled" : missing.length ? "needs_consent" : error ? "error" : "enabled",
			error: missing.length ? null : error,
			needs_permissions: missing.map((p) => ({ id: p, label: PERMISSIONS[p] })),
			tools: l?.tools?.map((t) => ({ name: t.name, label: t.label })) ?? [],
			skills: l?.skills?.map((k) => ({ name: k.name, description: k.description })) ?? [],
			status: l?.status ?? null,
		};
	}

	/**
	 * Disposes the current generation and loads enabled plugins again: runs
	 * each `activate(coursive)` once and dry-runs its Pi factory to learn its tools.
	 * Conversations opened afterwards get the new set (see extensionFactories).
	 */
	async reload() {
		await this.close();
		this.loaded = new Map();
		this.generation++;
		for (const [id, s] of Object.entries(this.state.plugins)) {
			if (!s.enabled) continue;
			const rec = { manifest: null, dir: null, mod: null, tools: [], skills: [], actions: new Map(), effects: [], error: null, coursive: null, status: null };
			this.loaded.set(id, rec);
			try {
				const dir = this.dirOf(id);
				rec.dir = dir;
				const installed = !s.source.startsWith("bundled:");
				if (installed && (!(await lstat(join(this.root, "pkgs"))).isDirectory() ||
					!(await lstat(dir)).isDirectory() || !(await lstat(join(dir, "package.json"))).isFile())) throw bad("插件目录或清单无效");
				rec.manifest = await this.readManifest(dir);
				if (rec.manifest.id !== id) throw bad("插件标识不匹配", 409);
				const missing = missingGrants(rec.manifest, s);
				if (missing.length) {
					rec.error = `更新后需要新权限：${missing.map((p) => PERMISSIONS[p]).join("、")}`;
					continue;
				}
				if (installed) verifyFiles(s.files, await packageIndex(dir));
				rec.skills = await readSkills(dir, rec.manifest.skills);
				if (!rec.manifest.agent) continue;
				if (installed && !Object.hasOwn(s.files, rec.manifest.agent.split(sep).join("/"))) throw bad("插件入口缺少校验记录", 409);
				rec.coursive = this.coursiveApi(rec);
				const mod = await loadPluginModule(join(dir, rec.manifest.agent), this.generation);
				if (mod.default !== undefined && typeof mod.default !== "function") throw new Error("agent 模块的 default 导出应为函数 (pi, coursive)");
				if (typeof mod.activate === "function") await mod.activate(rec.coursive);
				if (typeof mod.default === "function") await mod.default(this.wrapPi(stubPi(), rec, true), rec.coursive);
				rec.mod = mod;
			} catch (e) {
				rec.error = `加载失败：${e.message}`;
				await runEffects(rec);
				rec.tools = [];
				rec.actions.clear();
			}
		}
		this.inkInterest(this.inkHandlers().length > 0);
	}

	/** Pi inline extensions for a new conversation, one per loaded plugin. */
	extensionFactories(conversation) {
		const out = [];
		const host = this;
		for (const [id, rec] of this.loaded) {
			if (rec.error || typeof rec.mod?.default !== "function") continue;
			const scopedApi = conversation?.kind === "course" && conversation.course_id
				? this.courseApi(rec, conversation.course_id, conversation.spaceId)
				: rec.coursive;
			out.push({ name: id, factory: (pi) => rec.mod.default(this.wrapPi(pi, rec, false, conversation), scopedApi) });
		}
		return out;
	}

	enabled(id) {
		const rec = this.loaded.get(id);
		if (!rec || !this.state.plugins[id]?.enabled) throw bad("插件未启用", 404);
		if (rec.error) throw bad(rec.error, 409);
		return rec;
	}

	/** Runs every loaded plugin's cleanup (on reload and when the agent exits). */
	async close() {
		this.inkInterest(false);
		for (const l of this.loaded.values()) await runEffects(l);
		this.loaded = new Map();
	}

	/** find_tools groups: a plugin's tools, with its skills as the playbook. */
	groups() {
		const out = {};
		for (const [id, rec] of this.loaded) {
			if (rec.error || !rec.manifest || (!rec.tools.length && !rec.skills.length)) continue;
			const m = rec.manifest;
			out[`plugin:${id}`] = {
				label: m.title,
				tools: rec.tools.map((t) => t.name),
				descriptions: Object.fromEntries(rec.tools.map((t) => [t.name, t.description])),
				playbook: rec.skills.map((k) => `## ${k.name}\n${k.body}`).join("\n\n").slice(0, MAX_PLAYBOOK),
				words: `${m.title} ${m.summary} ${m.categories.map((c) => CATEGORIES[c]).join(" ")} ${id}`,
			};
		}
		return out;
	}

	/** System prompt lines naming each loaded plugin and how to reach it. */
	promptLines() {
		const groups = this.groups();
		const lines = [];
		for (const [id, rec] of this.loaded) {
			if (rec.error || !rec.manifest) continue;
			const g = groups[`plugin:${id}`];
			lines.push(`- ${rec.manifest.title}：${rec.manifest.summary}${g ? `（find_tools 加载 plugin:${id}）` : ""}`);
		}
		return lines;
	}
}

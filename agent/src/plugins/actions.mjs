import { bad, MAX_VIEW_BYTES, actionScope } from "./policy.mjs";
import { readWeb } from "./assets.mjs";

const MIN_TIMEOUT_MS = 1;
const MAX_TIMEOUT_MS = 60_000;

/** Runs an action handler under its own abort signal and timeout. */
async function invoke(handler, input, extra, timeoutMs) {
	const ac = new AbortController();
	let timer;
	return Promise.race([
		actionScope.run(ac.signal, async () => handler(input, { ...extra, signal: ac.signal })),
		new Promise((_, rej) => {
			const delayMs = typeof timeoutMs === "number" && Number.isFinite(timeoutMs) ? Math.trunc(timeoutMs) : 5_000;
			const expire = () => {
				ac.abort(bad("插件动作超时", 504));
				rej(ac.signal.reason);
			};
			if (delayMs > MAX_TIMEOUT_MS) timer = setTimeout(expire, MAX_TIMEOUT_MS);
			else if (delayMs < MIN_TIMEOUT_MS) timer = setTimeout(expire, MIN_TIMEOUT_MS);
			else timer = setTimeout(expire, delayMs);
		}),
	]).finally(() => clearTimeout(timer));
}

const BRIDGE_FORMS = ["statePatch", "navigation", "viewPatch", "notification"];

/** The daemon checks each form's fields; this host checks the shape and the size. */
function bridgeResult(r) {
	const keys = r && typeof r === "object" && !Array.isArray(r) ? Object.keys(r) : [];
	if (keys.length !== 1 || !BRIDGE_FORMS.includes(keys[0]) || !r[keys[0]] || typeof r[keys[0]] !== "object") {
		throw bad(`插件动作应返回 ${BRIDGE_FORMS.join("、")} 之一`, 502);
	}
	if (Buffer.byteLength(JSON.stringify(r)) > MAX_VIEW_BYTES) throw bad("动作结果过大", 502);
	return r;
}

function checkActionResult(m, r) {
	if (!r || typeof r !== "object") throw bad("插件动作没有返回结果", 502);
	if (r.view) {
		if (!m.views.includes(r.view.kind)) throw bad(`插件没有声明视图 ${r.view.kind}`, 502);
		if (Buffer.byteLength(JSON.stringify(r.view.data ?? null)) > MAX_VIEW_BYTES) throw bad("视图数据过大", 502);
		return {
			view: {
				kind: r.view.kind,
				version: 1,
				plugin: m.id,
				data: r.view.data,
				title: String(r.view.title ?? m.title).slice(0, 40),
			},
			toast: r.toast ? String(r.toast).slice(0, 120) : undefined,
		};
	}
	if (typeof r.prompt === "string") return { prompt: r.prompt.slice(0, 4000) };
	if (typeof r.open === "string") return { open: r.open };
	if (typeof r.toast === "string")
		return { toast: r.toast.slice(0, 120), ...(r.state && typeof r.state === "object" ? { state: r.state } : {}) };
	throw bad("插件动作返回了未知结果", 502);
}

export class PluginActions {
	constructor(host) {
		this.host = host;
	}
	/**
	 * Runs a contributed action for the app. The handler gets `{signal}`; on
	 * timeout the signal aborts, its plugin fetches are cancelled, and the
	 * Coursive API API calls it makes afterwards are refused.
	 */
	async runAction(id, name, context = {}) {
		const rec = this.host.enabled(id);
		const handler = rec.actions.get(name);
		if (!handler) throw bad(`插件没有动作 ${name}`, 404);
		return checkActionResult(rec.manifest, await invoke(handler, context, {}, this.host.actionTimeoutMs));
	}

	/**
	 * Runs a v3 action for the daemon's action bridge, which has already checked
	 * the plugin state, the permission, the arguments and the view revision. The
	 * handler gets the arguments and `{signal, state, viewId, instanceId,
	 * approved}`, and answers with one bridge result form. A write action runs
	 * only with `approved`, the proposal the user approved in the app; without
	 * it the bridge has turned the write into a pending proposal.
	 */
	async bridgeAction(
		id,
		actionId,
		/** @type {{args?: any, state?: any, viewId?: string, instanceId?: string, deadlineMs?: number, approved?: string}} */ {
			args = {},
			state = {},
			viewId = "",
			instanceId = "",
			deadlineMs = 0,
			approved = "",
		} = {},
	) {
		const rec = this.host.enabled(id);
		const action = rec.manifest.contributes.actions.find((a) => a.id === actionId);
		if (!action) throw bad(`插件没有动作 ${actionId}`, 404);
		if (action.write !== Boolean(approved))
			throw bad(action.write ? `写入动作 ${actionId} 需要你先批准` : `动作 ${actionId} 不是写入动作`, 409);
		const handler = rec.actions.get(action.action);
		if (!handler) throw bad(`插件没有注册动作 ${action.action}`, 404);
		const timeoutMs =
			Number.isFinite(deadlineMs) && deadlineMs > 0
				? Math.min(deadlineMs, this.host.actionTimeoutMs)
				: this.host.actionTimeoutMs;
		// The daemon encodes an empty map as null; a handler always gets objects.
		const object = (v) => (v && typeof v === "object" && !Array.isArray(v) ? v : {});
		/** @type {{state: any, viewId: string, instanceId: string, approved?: string, assist?: () => Promise<any>}} */
		const extra = { state: object(state), viewId, instanceId, ...(approved ? { approved: String(approved) } : {}) };
		let active = true;
		if (
			args?.study_request &&
			approved &&
			action.permission === "library.write" &&
			rec.manifest.permissions.includes("library.read") &&
			this.host.assist
		) {
			const { prompt, png } = args.study_request;
			let used = false;
			extra.assist = async () => {
				const signal = actionScope.getStore();
				if (!active || used || !signal || signal.aborted || this.host.enabled(id) !== rec) throw bad("请求已失效", 409);
				used = true;
				return this.host.assist({ prompt, png }, signal);
			};
		}
		try {
			return bridgeResult(await invoke(handler, object(args), extra, timeoutMs));
		} finally {
			active = false;
		}
	}

	inkHandlers() {
		const handlers = [];
		for (const [id, rec] of this.host.loaded) {
			const m = rec.manifest;
			if (
				m?.schema !== 3 ||
				!this.host.state.plugins[id]?.enabled ||
				!this.host.state.plugins[id].granted.includes("library.read") ||
				rec.error ||
				!m.permissions.includes("library.read") ||
				m.permissions.some((p) => ["network", "exec"].includes(p))
			)
				continue;
			const action = m.contributes.actions.find(
				(a) => a.id === "on_card_ink" && !a.write && a.permission === "library.read",
			);
			if (!action) continue;
			const handler = rec.actions.get(action.action);
			if (handler) handlers.push(handler);
		}
		return handlers;
	}

	async emitCardInk(event) {
		const { schema, traceId, scope, timeout_ms, cards } = event;
		if (
			schema !== "canvas.card.ink@1" ||
			typeof traceId !== "string" ||
			!/^[a-f0-9]{64}$/.test(scope) ||
			!Array.isArray(cards) ||
			cards.length > 4000 ||
			!Number.isInteger(timeout_ms) ||
			timeout_ms < 1 ||
			timeout_ms > 3000
		) {
			throw bad("无效的笔迹事件", 400);
		}
		const rows = cards.map(({ card_id, added, erased, last_active_ms }) => {
			if (
				typeof card_id !== "string" ||
				!/^[a-zA-Z0-9._:-]{1,100}$/.test(card_id) ||
				![added, erased, last_active_ms].every((n) => Number.isSafeInteger(n) && n >= 0)
			)
				throw bad("笔迹摘要无效", 400);
			return { card_id, added, erased, last_active_ms };
		});
		const calls = this.host
			.inkHandlers()
			.map((handler) =>
				invoke(handler, { schema, traceId, scope, timeout_ms, cards: structuredClone(rows) }, {}, timeout_ms),
			);
		await Promise.allSettled(calls);
		return { observers: calls.length };
	}

	async parsePage(id, { page, png, version }) {
		const m = this.host.enabled(id).manifest;
		if (
			m.schema !== 3 ||
			m.permissions.length !== 1 ||
			m.permissions[0] !== "library.read" ||
			!/^1(?:\.|$)/.test(version) ||
			!m.provides.some((p) => p.service === "document.parse" && p.version === version) ||
			!m.contributes.actions.some((a) => a.id === "parse_page" && !a.write && a.permission === "library.read")
		) {
			throw bad("本地解析器不可用", 403);
		}
		if (
			!Number.isInteger(page) ||
			page < 1 ||
			page > 5000 ||
			typeof png !== "string" ||
			!png.startsWith("iVBORw0KGgo") ||
			Buffer.byteLength(png, "base64") > 8 << 20
		)
			throw bad("无效的页面", 400);
		const result = await this.host.bridgeAction(id, "parse_page", { args: { page, png }, viewId: "document.parse" });
		const patch = result.viewPatch?.patch;
		if (patch?.page !== page || typeof patch.markdown !== "string") throw bad("无效的解析结果", 502);
		return { page, markdown: patch.markdown };
	}

	/**
	 * The resources of one web-ui page for the daemon, which builds the page
	 * (`POST /api/plugin-web/sessions`). Every file is read and hashed again and
	 * must match the index recorded at install, so a package changed on disk
	 * since then is refused rather than served.
	 */
	async webPage(id, pageId) {
		const rec = this.host.enabled(id);
		const page = rec.manifest.contributes.pages.find((p) => p.id === pageId && p.renderer === "web-ui");
		if (!page) throw bad(`插件没有网页页面 ${pageId}`, 404);
		const recorded = this.host.state.plugins[id].web;
		if (!recorded) throw bad("网页资源没有安装记录，请重新安装插件", 409);
		const files = await readWeb(rec.dir, rec.manifest.web);
		const paths = new Set([...Object.keys(recorded), ...files.map((f) => f.path)]);
		for (const p of paths) {
			if (recorded[p] !== files.find((f) => f.path === p)?.sha256)
				throw bad(`网页资源 ${p} 与安装时不一致，请重新安装插件`, 409);
		}
		return {
			pluginId: id,
			pageId,
			title: page.title,
			entry: page.entry,
			styles: page.styles,
			hosts: rec.manifest.hosts.filter((name) => this.host.state.plugins[id].hosts?.includes(name)),
			files: files.map((f) => ({ path: f.path, type: f.type, sha256: f.sha256, data: f.bytes.toString("base64") })),
		};
	}
}

import { extname, isAbsolute, normalize, sep } from "node:path";
import { problems, requirement, hostSupportsApi, SLOT_TARGETS, trimDotSlash } from "../plugin-manifest.mjs";
import { HOST_API_VERSION, PERMISSIONS, CATEGORIES, SURFACES, bad, ID, RESERVED, NAME, SEMVER, MAX_VIEW_BYTES } from "./policy.mjs";

// ---- versions ----

const parts = (v) => SEMVER.exec(v)?.slice(1, 4).map(Number) ?? null;
const cmp = (a, b) => a[0] - b[0] || a[1] - b[1] || a[2] - b[2];

/** SemVer precedence, including numeric identifiers in prerelease tags. */
export function compareVersions(a, b) {
	const core = cmp(parts(a) ?? [0, 0, 0], parts(b) ?? [0, 0, 0]);
	if (core) return core;
	const tags = v => v.slice(v.indexOf("-") + 1).split(".");
	if (!a.includes("-") || !b.includes("-")) return Number(b.includes("-")) - Number(a.includes("-"));
	const x = tags(a), y = tags(b);
	for (let i = 0; i < Math.min(x.length, y.length); i++) {
		if (x[i] === y[i]) continue;
		const left = /^\d+$/.test(x[i]), right = /^\d+$/.test(y[i]);
		if (left !== right) return left ? -1 : 1;
		if (left) return BigInt(x[i]) < BigInt(y[i]) ? -1 : 1;
		return x[i] < y[i] ? -1 : 1;
	}
	return x.length - y.length;
}
// ---- manifest ----

const str = (v, max, what) => {
	if (typeof v !== "string" || !v.trim() || v.length > max) throw bad(`${what} 应为 1–${max} 字的文本`);
	return v.trim();
};
export const list = (v, what) => {
	if (v === undefined) return [];
	if (!Array.isArray(v)) throw bad(`${what} 应为数组`);
	return v;
};
const relPath = (p, what) => {
	if (typeof p !== "string" || !p || isAbsolute(p) || /^[A-Za-z]:/.test(p) || p.includes("\\") || p.split(/[\\/]/).includes("..")) throw bad(`${what} 应为插件目录内的相对路径`);
	return normalize(p);
};

/** Validates a settings schema (the JSON Schema subset in the spec). */
export function validateSettingsSchema(schema) {
	if (schema === undefined) return { type: "object", properties: {} };
	if (schema?.type !== "object" || typeof schema.properties !== "object") throw bad("settings 应为 {type: object, properties}");
	for (const [key, p] of Object.entries(schema.properties)) {
		if (!NAME.test(key)) throw bad(`设置项名 ${key} 无效`);
		if (p.secret) throw bad("暂不支持 secret 设置项");
		if (!["string", "number", "integer", "boolean", "array"].includes(p.type)) throw bad(`设置项 ${key} 的 type 不受支持`);
		if (p.type === "array" && !["string", "number", "integer"].includes(p.items?.type)) throw bad(`设置项 ${key} 的 items.type 不受支持`);
		if (p.format && !["port", "path"].includes(p.format) && !["port", "path"].includes(p.items?.format)) throw bad(`设置项 ${key} 的 format 不受支持`);
		if (p.enum && !Array.isArray(p.enum)) throw bad(`设置项 ${key} 的 enum 应为数组`);
		str(p.title ?? key, 24, `设置项 ${key} 的 title`);
	}
	return schema;
}

function checkValue(p, v, key) {
	const fail = () => bad(`设置项「${p.title ?? key}」的值无效`);
	switch (p.type) {
		case "string":
			if (typeof v !== "string" || v.length > 1000) throw fail();
			if (p.format === "path" && v && !isAbsolute(v)) throw bad(`「${p.title ?? key}」应为绝对路径`);
			break;
		case "boolean":
			if (typeof v !== "boolean") throw fail();
			break;
		case "number":
		case "integer":
			if (typeof v !== "number" || !Number.isFinite(v) || (p.type === "integer" && !Number.isInteger(v))) throw fail();
			if ((p.minimum !== undefined && v < p.minimum) || (p.maximum !== undefined && v > p.maximum)) throw bad(`「${p.title ?? key}」应在 ${p.minimum ?? "-∞"}–${p.maximum ?? "∞"} 之间`);
			if (p.format === "port" && !(Number.isInteger(v) && v >= 1 && v <= 65535)) throw bad(`「${p.title ?? key}」应为 1–65535 的端口`);
			break;
		case "array":
			if (!Array.isArray(v) || v.length > 32) throw fail();
			for (const x of v) checkValue({ ...p.items, title: p.title }, x, key);
			break;
	}
	if (p.enum && !p.enum.includes(v)) throw bad(`「${p.title ?? key}」应为 ${p.enum.join("、")} 之一`);
}

/** Merges `input` into `old` values, with schema defaults; throws 400. */
export function applySettings(schema, input = {}, old = {}) {
	const out = {};
	for (const [key, p] of Object.entries(schema.properties)) {
		const v = key in input ? input[key] : key in old ? old[key] : p.default;
		if (v === undefined) continue;
		checkValue(p, v, key);
		out[key] = v;
	}
	return out;
}

export function validateManifest(pkg) {
	const m = pkg?.coursive;
	if (!m || typeof m !== "object") throw bad("package.json 缺少 coursive 字段");
	if(!("api" in m))throw Object.assign(bad("不支持旧版插件，请安装声明 coursive.api 的 v3 版本"), {incompatible:true});
	return manifestV3(pkg);
}

/** Common package metadata checked by the host. */
function basics(pkg, m) {
	if (!ID.test(m.id ?? "") || RESERVED.has(m.id)) throw bad("id 应为 2–32 位小写字母、数字或 -，以字母开头，且不能是保留名");
	if (!SEMVER.test(pkg.version ?? "")) throw bad("version 应为 semver，例如 1.0.0");
	const permissions = list(m.permissions, "permissions");
	for (const p of permissions) {
		if (p === "source") throw bad("source 权限属于来源插件，由守护进程的插件市场安装");
		if (!(p in PERMISSIONS)) throw bad(`未知权限 ${p}`);
	}
	const categories = list(m.categories, "categories");
	for (const c of categories) if (!(c in CATEGORIES)) throw bad(`未知分类 ${c}`);
	const exec = list(m.exec, "exec").map((c) => str(c, 200, "exec 命令"));
	if (exec.length && !permissions.includes("exec")) throw bad("声明 exec 命令需要 exec 权限");
	if (permissions.includes("exec") && !exec.length) throw bad("exec 权限需要在 exec 中列出命令");
	const hosts = list(m.hosts, "hosts").map((h) => str(h, 200, "hosts"));
	if (permissions.includes("network") && !hosts.length) throw bad("network 权限需要在 hosts 中列出域名");
	return {
		id: m.id,
		name: String(pkg.name ?? m.id),
		version: pkg.version,
		title: str(m.title, 24, "title"),
		summary: str(m.summary, 80, "summary"),
		description: typeof m.description === "string" ? m.description.slice(0, 2000) : "",
		icon: iconName(m.icon),
		author: typeof pkg.author === "string" ? pkg.author : (pkg.author?.name ?? ""),
		license: typeof pkg.license === "string" ? pkg.license : "",
		homepage: typeof pkg.homepage === "string" ? pkg.homepage : "",
		categories,
		permissions,
		exec,
		hosts,
		settings: validateSettingsSchema(m.settings),
		examples: list(m.examples, "examples")
			.slice(0, 6)
			.map((e) => str(e, 60, "examples")),
	};
}

const iconName = (v) => (/^[a-z_0-9]{1,40}$/.test(v ?? "") ? v : "extension");

function viewName(v) {
	if (!/^[a-z][a-z-]{1,23}$/.test(v ?? "")) throw bad(`视图名 ${v} 无效`);
	return v;
}

// Fields each v3 contribution may carry in this host (spec 0032). An unknown
// field is refused, so a typo does not silently drop a setting.
const V3_FIELDS = {
	navigation: ["id", "title", "icon", "page", "order"],
	pages: ["id", "title", "icon", "renderer", "document", "entry", "styles", "order"],
	slots: ["id", "target", "mode", "order", "priority", "document"],
	actions: ["id", "title", "icon", "action", "surface", "permission", "write", "params"],
};
const PARAM_TYPES = ["string", "number", "integer", "boolean", "object", "array"];

/**
 * A v3 manifest. The shared rules (plugin-manifest.mjs, the ones the validation
 * CLI and the daemon parser apply) run first; then the host checks what spec
 * 0032 leaves to each group: page and slot documents, the slot targets this
 * app has, action permissions and parameters, and links between entries. Only
 * the `pi` runtime runs here; a runtime of another kind must be optional.
 */
function manifestV3(pkg) {
	const first = problems(pkg)[0];
	if (first) throw bad(`${first.path}：${first.message}${first.hint ? `。${first.hint}` : ""}`);
	const m = pkg.coursive;
	if (!hostSupportsApi(m.api, HOST_API_VERSION)) throw Object.assign(bad(`需要插件接口 ${m.api}，当前为 ${HOST_API_VERSION}`), { incompatible: true });
	const base = basics(pkg, m);
	const runtime = list(m.runtime, "runtime");
	for (const r of runtime) if (r.kind !== "pi" && !r.optional) throw bad(`此版本不能运行 ${r.kind} 运行时；去掉它，或标为 optional`);
	const pis = runtime.filter((r) => r.kind === "pi");
	if (pis.length > 1) throw bad("只能声明一个 pi 运行时");
	const pi = pis[0];
	if (pi && typeof pi.entry !== "string") throw bad("pi 运行时的 entry 应为一个路径");
	const webs = runtime.filter((r) => r.kind === "web-ui");
	if (webs.length > 1) throw bad("只能声明一个 web-ui 运行时");
	if (webs[0] && typeof webs[0].entry !== "string") throw bad("web-ui 运行时的 entry 应为资源目录的路径");
	const web = webs[0] ? relPath(trimDotSlash(webs[0].entry), "web-ui 运行时的 entry") : null;

	const c = m.contributes ?? {};
	if (list(c.sources, "contributes.sources").length) throw bad("来源由守护进程的来源插件提供，不能声明在助手插件里");
	const group = (name) =>
		list(c[name], `contributes.${name}`).map((e) => {
			for (const k of Object.keys(e)) if (!V3_FIELDS[name].includes(k)) throw bad(`${name}「${e.id}」不支持字段 ${k}`);
			if (e.order !== undefined && !Number.isInteger(e.order)) throw bad(`${name}「${e.id}」的 order 应为整数`);
			return e;
		});
	const views = list(c.views, "contributes.views").map((v) => viewName(v?.id));
	if (views.length && !base.permissions.includes("views")) throw bad("声明视图需要 views 权限");

	const actions = group("actions").map((e) => {
		const action = e.action ?? e.id;
		if (!NAME.test(action)) throw bad(`actions「${e.id}」的 action 应为小写字母、数字或 _`);
		if (e.surface !== undefined && !SURFACES.includes(e.surface)) throw bad(`actions「${e.id}」的 surface 应为 ${SURFACES.join("、")} 之一`);
		if (e.permission !== undefined && !base.permissions.includes(e.permission)) throw bad(`actions「${e.id}」需要的权限 ${e.permission} 没有在 permissions 中声明`);
		if (e.write !== undefined && typeof e.write !== "boolean") throw bad(`actions「${e.id}」的 write 应为 true 或 false`);
		if (e.write && e.permission !== "library.write") throw bad(`写入动作「${e.id}」需要声明 permission: library.write`);
		return {
			id: e.id,
			title: str(e.title, 16, `actions「${e.id}」的 title`),
			icon: iconName(e.icon),
			action,
			...(e.surface ? { surface: e.surface } : {}),
			...(e.permission ? { permission: e.permission } : {}),
			write: e.write === true,
			...(e.params !== undefined ? { params: actionParams(e.params, e.id) } : {}),
		};
	});
	const actionIds = new Set(actions.map((a) => a.id));
	const document = (d, what) => {
		if (!d || typeof d !== "object" || Array.isArray(d) || d.schemaVersion !== 1 || !d.body || typeof d.body !== "object") {
			throw bad(`${what} 需要 document：{schemaVersion: 1, body: {…}}`);
		}
		if (Buffer.byteLength(JSON.stringify(d)) > MAX_VIEW_BYTES) throw bad(`${what} 的 document 过大`);
		for (const a of documentActions(d.body)) if (!actionIds.has(a)) throw bad(`${what} 的按钮指向未声明的动作 ${a}`);
		return d;
	};
	// A web-ui page names its script and styles inside the web-ui resource
	// directory; its optional document is the native page shown where Web UI
	// cannot render.
	const webFile = (p, ext, what) => {
		const path = relPath(typeof p === "string" ? trimDotSlash(p) : p, `${what}（${web}/ 目录内）`);
		if (!path.startsWith(`${web}${sep}`) || extname(path) !== ext) throw bad(`${what} 应为 ${web}/ 目录内的 ${ext} 文件`);
		return path.split(sep).join("/");
	};
	const pages = group("pages").map((e) => {
		const renderer = e.renderer ?? "declarative";
		const head = { id: e.id, title: str(e.title, 16, `pages「${e.id}」的 title`), icon: iconName(e.icon), renderer, order: e.order ?? 100 };
		if (renderer === "web-ui") {
			if (!web) throw bad(`pages「${e.id}」使用 web-ui，需要声明 web-ui 运行时：{kind: "web-ui", entry: "<资源目录>", optional: true}`);
			return {
				...head,
				entry: webFile(e.entry, ".js", `pages「${e.id}」的 entry`),
				styles: list(e.styles, `pages「${e.id}」的 styles`).map((p) => webFile(p, ".css", `pages「${e.id}」的 styles`)),
				...(e.document !== undefined ? { document: document(e.document, `pages「${e.id}」`) } : {}),
			};
		}
		if (renderer !== "declarative") throw bad(`pages「${e.id}」的 renderer ${renderer} 在此版本中不可用`);
		if (e.entry !== undefined || e.styles !== undefined) throw bad(`pages「${e.id}」的 entry 和 styles 只属于 web-ui 页面`);
		return { ...head, document: document(e.document, `pages「${e.id}」`) };
	});
	const slots = group("slots").map((e) => {
		const mode = SLOT_TARGETS[e.target];
		if (!mode) throw bad(`slots「${e.id}」的 target 应为 ${Object.keys(SLOT_TARGETS).join("、")} 之一`);
		if (e.mode !== undefined && e.mode !== mode) throw bad(`插槽 ${e.target} 的模式是 ${mode}，slots「${e.id}」写的是 ${e.mode}`);
		if (e.priority !== undefined && !Number.isInteger(e.priority)) throw bad(`slots「${e.id}」的 priority 应为整数`);
		return { id: e.id, target: e.target, mode, ...(mode === "keyed" ? { key: `${m.id}/${e.id}` } : {}), order: e.order ?? 100, priority: e.priority ?? 0, document: document(e.document, `slots「${e.id}」`) };
	});
	const pageIds = new Set(pages.map((p) => p.id));
	const navigation = group("navigation").map((e) => {
		if (!pageIds.has(e.page)) throw bad(`navigation「${e.id}」指向不存在的页面 ${e.page}`);
		return { id: e.id, title: str(e.title, 16, `navigation「${e.id}」的 title`), icon: iconName(e.icon), page: e.page, order: e.order ?? 100 };
	});
	return {
		...base,
		schema: 3,
		api: m.api,
		agent: pi ? relPath(trimDotSlash(pi.entry), "runtime.entry") : null,
		skills: list(pi?.skills, "runtime.skills").map((p) => relPath(trimDotSlash(p), "runtime.skills")),
		web: web && web.split(sep).join("/"),
		views,
		requires: list(m.requires, "requires").map(requirement).map((x) => ({ service: x.service, version: x.version, optional: x.optional === true })),
		provides: list(m.provides, "provides").map((x) => ({ service: x.service, version: x.version })),
		contributes: { noteViews: [], actions, exporters: [], pages, blocks: [], slots, navigation },
	};
}

/** An action's parameter shape: the one the daemon's action bridge checks. */
function actionParams(p, id) {
	if (!p || typeof p !== "object" || Array.isArray(p)) throw bad(`actions「${id}」的 params 应为 {required, properties, additional}`);
	const properties = p.properties ?? {};
	for (const [k, t] of Object.entries(properties)) {
		if (!NAME.test(k) || !PARAM_TYPES.includes(t)) throw bad(`actions「${id}」的参数 ${k} 的类型应为 ${PARAM_TYPES.join("、")} 之一`);
	}
	const required = list(p.required, `actions「${id}」的 params.required`);
	for (const k of required) if (!(k in properties)) throw bad(`actions「${id}」的必填参数 ${k} 没有在 properties 中声明`);
	return { required, properties, additional: p.additional === true };
}

/** The action ids the nodes of a document name. */
function documentActions(node, out = new Set()) {
	if (Array.isArray(node)) for (const n of node) documentActions(n, out);
	else if (node && typeof node === "object") {
		if (typeof node.action === "string") out.add(node.action);
		for (const v of Object.values(node)) if (v && typeof v === "object") documentActions(v, out);
	}
	return out;
}

/** Public shape of a manifest for the app. */
export const publicManifest = (m) => ({
	id: m.id,
	schema: m.schema,
	version: m.version,
	title: m.title,
	summary: m.summary,
	description: m.description,
	icon: m.icon,
	author: m.author,
	license: m.license,
	homepage: m.homepage,
	categories: m.categories,
	views: m.views,
	permissions: m.permissions.map((p) => ({ id: p, label: PERMISSIONS[p], ...(p === "exec" ? { detail: m.exec.join("、") } : p === "network" ? { detail: m.hosts.join("、") } : {}) })),
	settings: m.settings,
	examples: m.examples,
	requires: m.requires,
	provides: m.provides,
	contributes: m.contributes,
});

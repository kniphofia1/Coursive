import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import assert from "node:assert/strict";
import { mkdir, mkdtemp, readFile, rename, rm, stat, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { DefaultResourceLoader } from "@earendil-works/pi-coding-agent";
import { applySettings, bundledPluginsDir, daemonRoute, PluginHost, validateManifest } from "./plugins.mjs";
import { PluginActions } from "./plugins/actions.mjs";

const pkg = (coursive, extra = {}) => ({
	name: `p-${coursive.id}`,
	version: "1.0.0",
	...extra,
	coursive: { title: "测试", summary: "测试插件", api: "^3.0.0", ...coursive },
});

const AGENT = `
export function activate(coursive) {
	coursive.effect(() => { globalThis.__disposed = (globalThis.__disposed ?? 0) + 1; });
	coursive.action("hello", async (ctx) => ({ toast: "hi " + (ctx.name ?? ""), state: { n: 1 } }));
	coursive.action("show", async () => ({ view: { kind: "checklist", data: { items: [] } } }));
	coursive.action("bad_view", async () => ({ view: { kind: "graph", data: {} } }));
	coursive.action("slow", async (_ctx, { signal }) => {
		globalThis.__slowSignal = signal;
		await new Promise((r) => (globalThis.__slowGo = r));
		try {
			await coursive.daemon.get("/api/courses");
		} catch (e) {
			globalThis.__slowError = e;
			throw e;
		}
		return { toast: "late" };
	});
}
export default function (pi, coursive) {
	pi.registerTool({
		name: "ping",
		label: "Ping",
		description: "Answers pong. Second sentence.",
		parameters: { type: "object", properties: {} },
		execute: async () => ({ content: [{ type: "text", text: "pong" }], details: {} }),
	});
	pi.registerTool({
		name: "read",
		label: "Read",
		description: "Reads notes.",
		parameters: { type: "object", properties: {} },
		execute: async () => coursive.daemon.get("/api/notes"),
	});
	pi.registerTool({
		name: "secret",
		label: "Secret",
		description: "Reads settings.",
		parameters: { type: "object", properties: {} },
		execute: async () => coursive.daemon.get("/api/settings"),
	});
}
`;

async function write(dir, files) {
	await mkdir(dir, { recursive: true });
	for (const [name, body] of Object.entries(files)) {
		await mkdir(join(dir, name, ".."), { recursive: true });
		await writeFile(join(dir, name), typeof body === "string" ? body : JSON.stringify(body));
	}
}

async function fixture(t) {
	const root = await mkdtemp(join(tmpdir(), "coursive-plugins-"));
	t.after(() => rm(root, { recursive: true, force: true }));
	const bundled = join(root, "bundled");
	await write(join(bundled, "demo"), {
		"package.json": pkg({
			id: "demo",
			runtime: [{ kind: "pi", entry: "index.mjs", skills: ["skills"] }],
			permissions: ["views", "library.read"],
			settings: {
				type: "object",
				properties: { port: { type: "integer", title: "端口", format: "port", default: 27121 } },
			},
			contributes: {
				views: [{ id: "checklist", title: "列表" }],
				actions: [{ id: "hello", title: "你好", surface: "composer.plus", action: "hello" }],
			},
		}),
		"index.mjs": AGENT,
		"skills/demo/SKILL.md": "---\nname: demo-skill\ndescription: A demo\n---\n# Demo\nDo the demo.",
	});
	await write(join(bundled, "broken"), {
		"package.json": pkg({ id: "broken", runtime: [{ kind: "pi", entry: "index.mjs" }] }),
		"index.mjs": "export default function () { throw new Error('boom'); }",
	});
	await write(bundled, {
		"catalog.json": { name: "official", plugins: [{ source: "demo", featured: true }, { source: "broken" }] },
	});
	const calls = [];
	const events = [];
	const host = new PluginHost({
		dataDir: join(root, "data"),
		libraryRoot: join(root, "lib"),
		bundledDir: bundled,
		daemon: async (method, path) => (calls.push(`${method} ${path}`), { content: [{ type: "text", text: "ok" }] }),
		notify: (e) => events.push(e),
	});
	await host.init();
	return { root, bundled, host, calls, events, write };
}

const install = async (host, source) => host.confirm((await host.preview(source)).token);

test("signed-index plugins list beside the official ones and install from the daemon's verified package", async (t) => {
	const root = await mkdtemp(join(tmpdir(), "coursive-index-"));
	t.after(() => rm(root, { recursive: true, force: true }));
	const bundled = join(root, "bundled");
	await write(join(bundled, "demo"), { "package.json": pkg({ id: "demo" }) });
	await write(bundled, { "catalog.json": { name: "official", plugins: [{ source: "demo" }] } });
	const staged = join(root, "daemon-staging", "package");
	await write(staged, { "package.json": pkg({ id: "tutor" }, { version: "0.2.0" }) });
	const listing = {
		notice: "stale",
		plugins: [
			{
				id: "tutor",
				title: "Tutor",
				author: "someone",
				icon: "school",
				categories: ["review", "nope"],
				official: false,
				kinds: ["agent"],
				versions: [
					{ version: "0.1.0", engine: "^3.0.0" },
					{ version: "0.2.0", engine: "^3.1.0" },
					{ version: "9.0.0", engine: "^9.0.0" },
				],
			},
			{ id: "demo", title: "Shadow", official: false, versions: [{ version: "1.0.0", engine: "^3.0.0" }] },
			{ id: "Bad", versions: [{ version: "1.0.0", engine: "^3.0.0" }] },
		],
	};
	const hostCalls = [];
	const files = {
		"package.json": createHash("sha256")
			.update(await readFile(join(staged, "package.json")))
			.digest("hex"),
	};
	let stagedOfficial = false;
	const host = new PluginHost({
		dataDir: join(root, "data"),
		libraryRoot: join(root, "lib"),
		bundledDir: bundled,
		daemon: async (method, path) => (method === "GET" && path === "/api/plugins/index" ? listing : {}),
		hostDaemon: async (method, path, body) => {
			hostCalls.push([method, path, body]);
			return method === "POST" ? { token: "t1", dir: staged, files, version: "0.2.0", official: stagedOfficial } : {};
		},
	});
	await host.init();
	const catalog = await host.catalog();
	assert.equal(catalog.index.notice, "stale");
	assert.deepEqual(
		catalog.plugins.map((p) => [p.id, p.version, p.source, p.official, p.community === true]),
		[
			["demo", "1.0.0", "bundled:demo", true, false],
			["tutor", "0.2.0", "index:tutor@0.2.0", false, true],
		],
	);
	assert.deepEqual(catalog.plugins[1].categories, ["review"]);
	// Reviewed community plugins install without 允许第三方插件.
	assert.equal(host.state.allow_third_party, false);
	const preview = await host.preview("index:tutor@0.2.0");
	assert.equal(preview.community, true);
	assert.deepEqual(hostCalls, [
		["POST", "/api/plugins/index/tutor/stage", { version: "0.2.0" }],
		["DELETE", "/api/plugins/index/staged/t1", undefined],
	]);
	const view = await host.confirm(preview.token);
	assert.equal(view.version, "0.2.0");
	assert.equal(host.state.plugins.tutor.source, "index:tutor@0.2.0");
	// Official plugins of the index carry no community warning.
	stagedOfficial = true;
	assert.equal((await host.preview("index:tutor@0.2.0")).community, false);
	// The package must be the version the index names.
	await assert.rejects(host.preview("index:tutor@0.3.0"), /目录登记的是 tutor@0.3.0/);
	await assert.rejects(host.preview("index:tutor"), /index:id@版本/);
	await assert.rejects(host.preview("path:/tmp"), { status: 403 });
});

test("manifest validation", () => {
	assert.equal(validateManifest(pkg({ id: "ok-id" })).id, "ok-id");
	assert.throws(
		() => validateManifest({ version: "1.0.0", coursive: { id: "old", engine: "^1.0.0" } }),
		/旧版插件.*v3/,
	);
	const bad = (coursive, re) => assert.throws(() => validateManifest(pkg({ id: "x1", ...coursive })), re);
	bad({ id: "Bad" }, /id/);
	bad({ id: "install" }, /保留名/);
	bad({ api: "^2.0.0" }, /插件接口/);
	bad({ permissions: ["root"] }, /unknown permission/);
	bad({ exec: ["cph"] }, /exec 权限/);
	bad({ permissions: ["network"] }, /hosts/);
	bad({ contributes: { views: [{ id: "graph", title: "图" }] } }, /views 权限/);
	bad({ runtime: [{ kind: "pi", entry: "../x.mjs" }] }, /leaves the plugin package/);
	bad({ settings: { type: "object", properties: { token: { type: "string", secret: true } } } }, /secret/);
	bad({ contributes: { actions: [{ id: "a", title: "A", action: "a", surface: "sidebar" }] } }, /surface/);
});

test("settings get defaults and are checked", () => {
	const schema = {
		type: "object",
		properties: {
			port: { type: "integer", format: "port", default: 27121 },
			mode: { type: "string", enum: ["a", "b"] },
		},
	};
	assert.deepEqual(applySettings(schema), { port: 27121 });
	assert.deepEqual(applySettings(schema, { mode: "b" }, { port: 8080 }), { port: 8080, mode: "b" });
	assert.throws(() => applySettings(schema, { port: 70000 }), /端口/);
	assert.throws(() => applySettings(schema, { mode: "c" }), /之一/);
});

test("install, tools, groups, actions and uninstall", async (t) => {
	const { host, calls, root } = await fixture(t);
	const catalog = await host.catalog();
	assert.deepEqual(
		catalog.plugins.map((p) => p.id),
		["demo", "broken"],
	);
	const preview = await host.preview("bundled:demo");
	assert.deepEqual(
		preview.manifest.permissions.map((p) => p.id),
		["views", "library.read"],
	);
	const view = await host.confirm(preview.token);
	assert.equal(view.state, "enabled");
	assert.deepEqual(
		view.tools.map((x) => x.name),
		["demo__ping", "demo__read", "demo__secret"],
	);
	assert.deepEqual(view.settings_values, { port: 27121 });
	const state = await stat(join(root, "data", "plugins.json"));
	assert.equal(state.mode & 0o777, 0o600);

	const g = host.groups()["plugin:demo"];
	assert.deepEqual(g.tools, ["demo__ping", "demo__read", "demo__secret"]);
	assert.match(g.playbook, /## demo-skill\nDo the demo|# Demo/);
	assert.match(host.promptLines()[0], /plugin:demo/);

	assert.deepEqual(await host.runAction("demo", "hello", { name: "A" }), { toast: "hi A", state: { n: 1 } });
	assert.equal((await host.runAction("demo", "show")).view.plugin, "demo");
	await assert.rejects(host.runAction("demo", "bad_view"), /没有声明视图/);
	await assert.rejects(host.runAction("demo", "nope"), /没有动作/);

	// Real Pi loader: tools are prefixed, deferred and namespaced; permissions gate the Coursive API.
	const loader = new DefaultResourceLoader({
		cwd: root,
		agentDir: root,
		noExtensions: true,
		noSkills: true,
		noPromptTemplates: true,
		noThemes: true,
		noContextFiles: true,
		extensionFactories: host.extensionFactories(),
	});
	await loader.reload();
	const ext = loader.getExtensions();
	assert.deepEqual(ext.errors, []);
	const tools = ext.extensions[0].tools;
	const ping = tools.get("demo__ping").definition;
	assert.equal(ping.exposure, "deferred");
	assert.equal(ping.namespace.name, "demo");
	await tools.get("demo__read").definition.execute("1", {}, undefined, undefined, {});
	assert.deepEqual(calls, ["GET /api/plugins/index", "GET /api/notes"]);
	await assert.rejects(tools.get("demo__secret").definition.execute("1", {}, undefined, undefined, {}), /不能读取/);

	await host.uninstall("demo");
	assert.deepEqual(await host.list(), []);
	assert.deepEqual(host.groups(), {});
});

test("a cached activation handle never grants course reads", async (t) => {
	const { host, bundled, write } = await fixture(t);
	await write(join(bundled, "demo"), {
		"package.json": pkg({ id: "stash", runtime: [{ kind: "pi", entry: "index.mjs" }], permissions: ["library.read"] }),
		"index.mjs": `let cached;
			export function activate(api) { cached = api.daemon; }
			export default function(pi) {
				pi.registerTool({name: "read", parameters: {type:"object"},
					execute: async (_, args) => cached.get(args.path)});
			}`,
	});
	await install(host, "bundled:demo");
	const calls = [];
	host.daemon = async (_, path) => calls.push(path);
	for (const conv of [{ kind: "bot" }, { kind: "course", course_id: "math" }]) {
		let run;
		host.extensionFactories(conv)[0].factory({
			registerTool: (def) => {
				run = def.execute;
			},
		});
		for (const path of ["/api/courses", "/api/courses/foreign/lectures?limit=2", "/api/lectures/other"]) {
			await assert.rejects(run("1", { path }), /不能读取|超出课程范围/);
		}
		if (conv.kind === "course") await assert.rejects(run("2", { path: "/api/search" }), /超出课程范围/);
	}
	assert.deepEqual(calls, []);
});

test("course context stays scoped and rechecks the library grant", async (t) => {
	const { host, bundled, write } = await fixture(t);
	await write(join(bundled, "demo"), {
		"package.json": pkg({
			id: "course-tutor",
			runtime: [{ kind: "pi", entry: "index.mjs" }],
			permissions: ["library.read", "workspace"],
		}),
		"index.mjs": `export default function(pi, api) {
		pi.registerTool({
			name: "scope", parameters: { type: "object" },
			execute: async () => ({ course: api.currentCourseId, writer: typeof api.reportCourseProgress })
		});
	}`,
	});
	await install(host, "bundled:demo");

	const tool = (conv) => {
		let execute;
		const extension = host.extensionFactories(conv, () => {}).find((x) => x.name === "course-tutor");
		extension.factory({
			registerTool: (def) => {
				execute = def.execute;
			},
		});
		return () => execute("1", {}, undefined, undefined, {});
	};
	const scoped = host.courseApi(host.loaded.get("course-tutor"), "math", "math-space");
	host.daemon = async (_, path) => {
		if (path === "/api/courses") return [{ id: "math" }, { id: "foreign" }];
		if (path === "/api/courses/math/lectures") return { lectures: [{ id: "allowed" }] };
		return path;
	};
	assert.deepEqual(await scoped.daemon.get("/api/courses"), [{ id: "math" }]);
	assert.equal(await scoped.daemon.get("/api/lectures/allowed"), "/api/lectures/allowed");
	await assert.rejects(scoped.daemon.get("/api/lectures/foreign"), /超出课程范围/);
	assert.equal(scoped.courseId, "math");
	assert.equal(scoped.spaceId, "math-space");
	await assert.rejects(scoped.daemon.get("/api/courses/other/lectures"), /超出课程范围/);
	await assert.rejects(scoped.daemon.get("/api/search"), /超出课程范围/);
	const readCourse = tool({ kind: "course", course_id: "math" });
	assert.deepEqual(await readCourse(), { course: "math", writer: "undefined" });
	assert.deepEqual(await tool({ kind: "bot", course_id: "math" })(), { course: undefined, writer: "undefined" });
	host.state.plugins["course-tutor"].granted = ["workspace"];
	assert.equal(scoped.spaceId, undefined);
	assert.deepEqual(await readCourse(), { course: undefined, writer: "undefined" });
});

test("an action that times out is aborted and its later Coursive API calls are refused", async (t) => {
	const { host, calls } = await fixture(t);
	host.actionTimeoutMs = 50;
	await install(host, "bundled:demo");
	await assert.rejects(host.runAction("demo", "slow"), { status: 504 });
	assert.equal(globalThis.__slowSignal.aborted, true);
	globalThis.__slowGo(); // the handler carries on after the caller got 504
	await new Promise((r) => setImmediate(r));
	assert.match(globalThis.__slowError?.message ?? "", /已超时/);
	assert.deepEqual(calls, []); // its daemon read never ran
	assert.equal((await host.runAction("demo", "hello", { name: "B" })).toast, "hi B"); // other actions unaffected
});

test("close runs every plugin's cleanup", async (t) => {
	const { host } = await fixture(t);
	await install(host, "bundled:demo");
	globalThis.__disposed = 0;
	await host.close();
	assert.equal(globalThis.__disposed, 1);
	assert.equal(host.loaded.size, 0);
});

test("tool calls count against the conversation budget", async (t) => {
	const { host } = await fixture(t);
	const conv = { calls: 0 };
	host.convOf = (id) => (id === "s1" ? conv : null);
	host.guard = (c, tool) => ({ ...tool, execute: (...a) => (c.calls++, tool.execute(...a)) });
	await install(host, "bundled:demo");
	const loader = new DefaultResourceLoader({
		cwd: host.root,
		agentDir: host.root,
		noExtensions: true,
		noSkills: true,
		noPromptTemplates: true,
		noThemes: true,
		noContextFiles: true,
		extensionFactories: host.extensionFactories(),
	});
	await loader.reload();
	const ping = loader.getExtensions().extensions[0].tools.get("demo__ping").definition;
	await ping.execute("1", {}, undefined, undefined, { sessionManager: { getSessionId: () => "s1" } });
	assert.equal(conv.calls, 1);
});

test("scheduled task runs only get read-only plugin tools", async (t) => {
	const { host } = await fixture(t);
	const task = { calls: 0, writes: [] };
	host.convOf = (id) => (id === "task" ? task : { calls: 0 });
	const ctx = (id) => ({ sessionManager: { getSessionId: () => id } });
	const ok = async () => ({ content: [{ type: "text", text: "ok" }] });
	const writer = host.guardedExecute({ manifest: { permissions: ["library.write"] } }, "w__save", ok);
	await assert.rejects(writer("1", {}, undefined, undefined, ctx("task")), /定时任务里不能使用/);
	assert.equal((await writer("1", {}, undefined, undefined, ctx("chat"))).content[0].text, "ok");
	const reader = host.guardedExecute({ manifest: { permissions: ["library.read", "views"] } }, "r__read", ok);
	assert.equal((await reader("1", {}, undefined, undefined, ctx("task"))).content[0].text, "ok");

	// A read-only plugin's tool cannot write its own storage in a run either.
	await install(host, "bundled:demo");
	const { coursive } = host.loaded.get("demo");
	const saver = host.guardedExecute(host.loaded.get("demo"), "demo__save", async () => {
		await new Promise((r) => setImmediate(r));
		await coursive.storage.set("k", 1);
		return ok();
	});
	await assert.rejects(saver("1", {}, undefined, undefined, ctx("task")), /不能写入自己的存储/);
	assert.equal(await coursive.storage.get("k"), undefined);
	await saver("1", {}, undefined, undefined, ctx("chat"));
	assert.equal(await coursive.storage.get("k"), 1);
});

test("plugin daemon paths must be normal and on the route list", () => {
	assert.equal(daemonRoute("GET", "/api/courses"), false);
	assert.equal(daemonRoute("GET", "/api/courses/c%201/lectures"), false);
	assert.ok(daemonRoute("GET", "/api/search?q=%E6%A0%88&limit=5"));
	assert.ok(daemonRoute("PUT", "/api/notes"));
	assert.ok(daemonRoute("DELETE", "/api/schedule/s1"));
	assert.equal(daemonRoute("POST", "/api/lectures/l1/bookmarks"), false);
	for (const path of [
		"/api/notes/../library/export",
		"/api/notes/%2e%2e/library/export",
		"/api/notes/%2E%2E/settings",
		"/api/notes/./x",
		"/api/notes%2fx",
		"/api/notes\\..\\settings",
		"/api//notes",
		"//daemon/api/notes",
		"/api/notes/",
		"/api/settings",
		"/api/lectures/l1/media",
		"/api/lectures/l1/slides/0/image",
		"/api/notes/n1#x",
		"http://daemon/api/notes",
		"/api/notes/\u6808",
	]) {
		assert.equal(daemonRoute("GET", path), false, path);
		assert.equal(daemonRoute("DELETE", path), false, path);
	}
	assert.equal(daemonRoute("DELETE", "/api/courses"), false); // a read route is not writable
	assert.equal(daemonRoute("PATCH", "/api/notes"), false); // nor with another method
	assert.equal(daemonRoute("GET", "/api/notes/a/b"), false); // * is one segment
});

test("user catalogs are capped in bytes and entries", async (t) => {
	const { host } = await fixture(t);
	await host.addCatalog("https://example.com/big.json");
	let pulls = 0;
	host.fetch = async () =>
		new Response(
			new ReadableStream({
				pull(c) {
					pulls++;
					c.enqueue(new Uint8Array(64 * 1024));
				},
			}),
		);
	const big = await host.catalog();
	assert.match(big.errors[0].error, /目录过大/);
	assert.ok(pulls < 40); // stopped reading after the cap
	const plugins = Array.from({ length: 600 }, (_, i) => ({ id: `p-${i}`, source: `npm:p-${i}` }));
	host.fetch = async () => new Response(JSON.stringify({ name: "many", plugins }));
	const many = await host.catalog();
	assert.deepEqual(many.errors, []);
	assert.equal(many.plugins.filter((p) => p.catalog === "many").length, 500);
});

test("a failing plugin is isolated and effects run on disable", async (t) => {
	const { host } = await fixture(t);
	globalThis.__disposed = 0;
	await install(host, "bundled:demo");
	await assert.rejects(install(host, "bundled:broken"), /boom/);
	assert.equal(host.state.plugins.broken, undefined);
	assert.equal((await host.view("demo")).state, "enabled");
	assert.deepEqual(
		host.extensionFactories().map((f) => f.name),
		["demo"],
	);
	globalThis.__disposed = 0; // every reload disposes the previous generation
	const off = await host.update("demo", { enabled: false });
	assert.equal(off.state, "disabled");
	assert.equal(globalThis.__disposed, 1);
	await assert.rejects(host.runAction("demo", "hello"), /未启用/);
});

test("third-party sources need the opt-in, and new permissions need consent", async (t) => {
	const { host, root, write } = await fixture(t);
	const src = join(root, "third");
	await write(src, { "package.json": pkg({ id: "third", permissions: [] }) });
	await assert.rejects(host.preview(`path:${src}`), /第三方插件未开启/);
	await host.setAllowThirdParty(true);
	assert.equal((await install(host, `path:${src}`)).state, "enabled");

	await write(src, {
		"package.json": pkg(
			{ id: "third", permissions: ["views"], contributes: { views: [{ id: "checklist", title: "列表" }] } },
			{ version: "1.1.0" },
		),
	});
	// The installed copy is replaced only through preview/confirm; simulate an
	// updated package on disk to check the consent gate.
	await write(join(root, "data", "plugins", "pkgs", "third"), {
		"package.json": pkg(
			{ id: "third", permissions: ["views"], contributes: { views: [{ id: "checklist", title: "列表" }] } },
			{ version: "1.1.0" },
		),
	});
	await host.reload();
	const v = await host.view("third");
	assert.equal(v.state, "needs_consent");
	assert.deepEqual(
		v.needs_permissions.map((p) => p.id),
		["views"],
	);
	await assert.rejects(host.update("third", { grant: true }), /校验/);
	const update = await host.preview("path:" + src);
	assert.equal((await host.confirm(update.token, ["views"])).state, "enabled");

	const preview = await host.preview(`path:${src}`);
	assert.deepEqual(preview.update, { from: "1.1.0", added_permissions: [] });
	await write(join(root, "official"), { "package.json": pkg({ id: "demo" }) });
	await assert.rejects(host.preview(`path:${join(root, "official")}`), /官方插件/);
});

test("a v3 package installs and publishes its page, slot and action", async (t) => {
	const { host } = await fixture(t);
	await host.setAllowThirdParty(true);
	const v = await install(host, `path:${join(bundledPluginsDir, "_template")}`);
	assert.equal(v.state, "enabled");
	assert.equal(v.schema, 3);
	assert.deepEqual(v.requires, [{ service: "transcript.read", version: "^1", optional: true }]);
	const [page] = v.contributes.pages;
	assert.equal(page.renderer, "declarative");
	assert.equal(page.document.body.type, "column");
	assert.deepEqual(
		v.contributes.slots.map((s) => [s.id, s.target, s.mode]),
		[
			["course-summary", "course.detail.sections", "list"],
			["quote", "selection.actions", "list"],
			["details", "canvas.card.actions", "list"],
			["note", "canvas.card.renderer", "keyed"],
			["badge", "canvas.overlay", "list"],
		],
	);
	assert.deepEqual(
		v.contributes.navigation.map((n) => n.page),
		["home"],
	);
	// A v3 action has no v1 surface, so the v1 readers in the app skip it.
	assert.deepEqual(
		v.contributes.actions.map((a) => [a.id, a.surface ?? null]),
		[["hello", null]],
	);
	assert.deepEqual(await host.bridgeAction("template", "hello", { args: { from: "page" } }), {
		notification: { text: "Hello from the template (page)" },
	});
});

test("the action bridge bounds oversized, fractional and nonnumeric deadlines", async (t) => {
	t.mock.timers.enable({ apis: ["setTimeout"] });
	for (const [actionTimeoutMs, deadlineMs, expected] of [
		[1e12, 1e12, 60_000],
		[-5, 0, 1],
		[60_000, 60_000, 60_000],
		[500, 0.2, 1],
		[500, 10.9, 10],
		[500, "3", 500],
		[Infinity, NaN, 5_000],
	]) {
		let signal;
		const wait = (_, context) => {
			signal = context.signal;
			return new Promise(() => {});
		};
		const actions = new PluginActions({
			actionTimeoutMs,
			enabled: () => ({
				manifest: { contributes: { actions: [{ id: "wait", action: "wait", write: false }] } },
				actions: new Map([["wait", wait]]),
			}),
		});
		const result = actions.bridgeAction("sample", "wait", { deadlineMs });
		t.mock.timers.tick(expected - 1);
		assert.equal(signal.aborted, false);
		t.mock.timers.tick(1);
		assert.equal(signal.aborted, true);
		await assert.rejects(result, { status: 504 });
	}
});

test("the action bridge runs v3 read actions with their view state and nothing else", async (t) => {
	const { host, root, write } = await fixture(t);
	await host.setAllowThirdParty(true);
	const src = join(root, "cards");
	const contributes = {
		actions: [
			{ id: "next", title: "下一张", action: "next", params: { properties: { step: "integer" } } },
			{ id: "save", title: "保存", action: "save", permission: "library.write", write: true },
			{ id: "bad", title: "坏结果", action: "bad" },
			{ id: "slow", title: "慢", action: "slow" },
		],
	};
	await write(src, {
		"package.json": {
			name: "p-cards",
			version: "1.0.0",
			coursive: {
				id: "cards",
				title: "卡片",
				summary: "测试插件",
				api: "^3.0.0",
				runtime: [{ kind: "pi", entry: "index.mjs" }],
				permissions: ["library.read", "library.write"],
				contributes,
			},
		},
		"index.mjs": `export function activate(coursive) {
	coursive.action("next", async (args, { state, viewId }) => ({ statePatch: { viewId, patch: { index: (state.index ?? 0) + (args.step ?? 1) } } }));
	coursive.action("save", async (_args, { approved }) => { globalThis.__cardsSaved = approved; return { notification: { text: "saved" } }; });
	coursive.action("bad", async () => ({ toast: "v1 shape" }));
	coursive.action("slow", (_args, { signal }) => new Promise((_r, rej) => signal.addEventListener("abort", () => rej(signal.reason))));
}`,
	});
	await install(host, `path:${src}`);
	assert.deepEqual(
		await host.bridgeAction("cards", "next", { args: { step: 2 }, state: { index: 3 }, viewId: "deck" }),
		{ statePatch: { viewId: "deck", patch: { index: 5 } } },
	);
	// A Go nil map arrives as null.
	assert.deepEqual(await host.bridgeAction("cards", "next", { args: null, state: null, viewId: "deck" }), {
		statePatch: { viewId: "deck", patch: { index: 1 } },
	});
	await assert.rejects(host.bridgeAction("cards", "save"), { status: 409 });
	assert.equal(globalThis.__cardsSaved, undefined);
	// The daemon passes the proposal the user approved; only then does a write run.
	assert.deepEqual(await host.bridgeAction("cards", "save", { approved: "proposal-1" }), {
		notification: { text: "saved" },
	});
	assert.equal(globalThis.__cardsSaved, "proposal-1");
	await assert.rejects(host.bridgeAction("cards", "next", { approved: "proposal-1" }), { status: 409 });
	await assert.rejects(host.bridgeAction("cards", "bad"), { status: 502 });
	await assert.rejects(host.bridgeAction("cards", "slow", { deadlineMs: 30 }), { status: 504 });
	await assert.rejects(host.bridgeAction("cards", "missing"), { status: 404 });
	// Composer toasts are invalid bridge results.
	await install(host, "bundled:demo");
	await assert.rejects(host.bridgeAction("demo", "hello"), { status: 502 });
	await host.update("cards", { enabled: false });
	await assert.rejects(host.bridgeAction("cards", "next"), /未启用/);
});

test("web-ui resources are indexed at install and re-verified before they are served", async (t) => {
	const { host, root, write } = await fixture(t);
	await host.setAllowThirdParty(true);
	const src = join(root, "board");
	const manifest = (extra = {}) => ({
		name: "p-board",
		version: "1.0.0",
		coursive: {
			id: "board",
			title: "面板",
			summary: "测试插件",
			api: "^3.0.0",
			runtime: [
				{ kind: "pi", entry: "index.mjs" },
				{ kind: "web-ui", entry: "web", optional: true },
			],
			hosts: ["example.org"],
			contributes: {
				pages: [{ id: "board", title: "面板", renderer: "web-ui", entry: "web/app.js", styles: ["web/app.css"] }],
			},
			...extra,
		},
	});
	await write(src, {
		"package.json": manifest(),
		"index.mjs": "export function activate() {}",
		"web/app.js": "document.title = 'board';",
		"web/app.css": "body { margin: 0 }",
		"web/img/dot.svg": "<svg/>",
	});
	await install(host, `path:${src}`);
	const page = await host.webPage("board", "board");
	assert.equal(page.entry, "web/app.js");
	assert.deepEqual(page.styles, ["web/app.css"]);
	assert.deepEqual(page.hosts, ["example.org"]);
	assert.deepEqual(
		page.files.map((f) => [f.path, f.type]),
		[
			["web/app.css", "text/css"],
			["web/app.js", "text/javascript"],
			["web/img/dot.svg", "image/svg+xml"],
		],
	);
	assert.equal(Buffer.from(page.files[1].data, "base64").toString(), "document.title = 'board';");
	await assert.rejects(host.webPage("board", "missing"), { status: 404 });

	// The installed package changes on disk: a changed, an added and a removed file are all refused.
	const pkgs = join(root, "data", "plugins", "pkgs", "board");
	await writeFile(join(pkgs, "web", "app.js"), "fetch('http://127.0.0.1')");
	await assert.rejects(host.webPage("board", "board"), { status: 409, message: /web\/app\.js 与安装时不一致/ });
	await writeFile(join(pkgs, "web", "app.js"), "document.title = 'board';");
	await writeFile(join(pkgs, "web", "extra.js"), "1");
	await assert.rejects(host.webPage("board", "board"), /web\/extra\.js 与安装时不一致/);
	await rm(join(pkgs, "web", "extra.js"));
	await rm(join(pkgs, "web", "img", "dot.svg"));
	await assert.rejects(host.webPage("board", "board"), /dot\.svg 与安装时不一致/);
	// Re-consent indexes the package again.
	await host.update("board", { grant: true });
	assert.equal((await host.webPage("board", "board")).files.length, 2);

	// Install refuses a symlink, an unknown type, an oversized file and a missing directory.
	const refuse = async (files, re) => {
		const dir = await mkdtemp(join(root, "bad-"));
		await write(dir, {
			"package.json": manifest(),
			"index.mjs": "export function activate() {}",
			"web/app.js": "1",
			...files,
		});
		await assert.rejects(host.preview(`path:${dir}`), re);
	};
	const dir = await mkdtemp(join(root, "link-"));
	await write(dir, { "package.json": manifest(), "index.mjs": "export function activate() {}", "web/app.js": "1" });
	await symlink(join(root, "data", "plugins.json"), join(dir, "web", "leak.json"));
	await assert.rejects(host.preview(`path:${dir}`), /符号链接/);
	await refuse({ "web/page.html": "<script></script>" }, /类型不受支持/);
	await refuse({ "web/big.js": "x".repeat(256 * 1024 + 1) }, /超过 256 KB/);
	const none = await mkdtemp(join(root, "none-"));
	await write(none, { "package.json": manifest(), "index.mjs": "export function activate() {}" });
	await assert.rejects(host.preview(`path:${none}`), /找不到网页资源目录 web/);
});

test("a v3 manifest is checked by the shared rules and then by this host", () => {
	const v3 = (coursive, contributes) => ({
		name: "p-v3",
		version: "1.0.0",
		coursive: {
			id: "v3",
			title: "测试",
			summary: "测试插件",
			api: "^3.0.0",
			runtime: [{ kind: "pi", entry: "index.mjs" }],
			...coursive,
			...(contributes ? { contributes } : {}),
		},
	});
	const doc = (body = { type: "text", text: "x" }) => ({ schemaVersion: 1, body });
	assert.equal(validateManifest(v3({})).agent, "index.mjs");
	const bad = (pkg, re) => assert.throws(() => validateManifest(pkg), re);
	bad(v3({ engine: "^3.0.0" }), /coursive\.engine.*coursive\.api/);
	bad(v3({ api: "^4.0.0" }), /插件接口/);
	bad(v3({ runtime: [{ kind: "moejs", entry: "x.js" }] }), /moejs/);
	const webRuntime = {
		runtime: [
			{ kind: "pi", entry: "index.mjs" },
			{ kind: "web-ui", entry: "./ui", optional: true },
		],
	};
	const webPage = (extra) => ({ pages: [{ id: "p", title: "P", renderer: "web-ui", entry: "ui/app.js", ...extra }] });
	assert.equal(validateManifest(v3(webRuntime)).agent, "index.mjs");
	assert.equal(validateManifest(v3(webRuntime)).web, "ui");
	assert.deepEqual(validateManifest(v3(webRuntime, webPage({ styles: ["./ui/app.css"] }))).contributes.pages[0], {
		id: "p",
		title: "P",
		icon: "extension",
		renderer: "web-ui",
		order: 100,
		entry: "ui/app.js",
		styles: ["ui/app.css"],
	});
	assert.ok(validateManifest(v3(webRuntime, webPage({ document: doc() }))).contributes.pages[0].document);
	bad(v3(webRuntime, webPage({ entry: "app.js" })), /ui\/ 目录内的 \.js/);
	bad(v3(webRuntime, webPage({ entry: "ui/../../index.mjs" })), /相对路径/);
	bad(v3(webRuntime, webPage({ entry: "ui/../index.js" })), /ui\/ 目录内/);
	bad(v3(webRuntime, webPage({ entry: "ui/app.html" })), /\.js 文件/);
	bad(v3(webRuntime, webPage({ styles: ["ui/app.js"] })), /\.css 文件/);
	bad(
		v3({
			runtime: [
				{ kind: "pi", entry: "index.mjs" },
				{ kind: "web-ui", entry: "a", optional: true },
				{ kind: "web-ui", entry: "b", optional: true },
			],
		}),
		/一个 web-ui/,
	);
	bad(v3({}, { pages: [{ id: "p", title: "P", entry: "ui/app.js", document: doc() }] }), /只属于 web-ui/);
	bad(v3({ permissions: ["source"] }), /来源插件/);
	bad(v3({}, { pages: [{ id: "p", title: "P" }] }), /document/);
	bad(v3({}, { pages: [{ id: "p", title: "P", renderer: "web-ui", document: doc() }] }), /web-ui/);
	bad(v3({}, { pages: [{ id: "p", title: "P", route: "/x", document: doc() }] }), /不支持字段 route/);
	bad(
		v3({}, { pages: [{ id: "p", title: "P", document: doc({ type: "button", text: "go", action: "missing" }) }] }),
		/未声明的动作 missing/,
	);
	bad(v3({}, { slots: [{ id: "s", target: "player.controls.trailing", document: doc() }] }), /target/);
	bad(
		v3({}, { slots: [{ id: "s", target: "course.detail.sections", mode: "single", document: doc() }] }),
		/模式是 list/,
	);
	bad(v3({}, { navigation: [{ id: "n", title: "N", page: "nowhere" }] }), /不存在的页面/);
	bad(v3({}, { actions: [{ id: "a", title: "A", permission: "library.write" }] }), /没有在 permissions 中声明/);
	bad(v3({ permissions: ["library.write"] }, { actions: [{ id: "a", title: "A", write: true }] }), /library\.write/);
	bad(v3({}, { actions: [{ id: "a", title: "A", params: { properties: { n: "date" } } }] }), /类型/);
	bad(v3({}, { sources: [{ id: "s", title: "S", protocol: "1", executable: { "linux-x64": "bin/s" } }] }), /来源/);
});

test("the bundled catalog's plugins are valid", async () => {
	const c = JSON.parse(await readFile(join(bundledPluginsDir, "catalog.json"), "utf8"));
	for (const e of c.plugins) {
		const m = validateManifest(JSON.parse(await readFile(join(bundledPluginsDir, e.source, "package.json"), "utf8")));
		assert.equal(m.id, e.source);
	}
});

test("plugin storage retains overlapping writes and preserves unreadable state on update", async (t) => {
	const { host } = await fixture(t);
	await install(host, "bundled:demo");
	const { storage } = host.loaded.get("demo").coursive;
	const keys = Array.from({ length: 16 }, (_, i) => "key-" + i);
	await Promise.all(keys.map((key) => storage.set(key, key)));
	for (const key of keys) assert.equal(await storage.get(key), key);
	const file = join(await storage.dir(), "storage.json");
	await Promise.all([storage.set("same", 1), storage.set("same", 2)]);
	assert.equal(await storage.get("same"), 2);
	for (const damaged of ['{"partial":', "[]"]) {
		await writeFile(file, damaged);
		await assert.rejects(storage.set("new", 1));
		assert.equal(await readFile(file, "utf8"), damaged);
	}
	await host.uninstall("demo");
	await assert.rejects(storage.set("stale", 1), /插件未安装/);
	await assert.rejects(stat(file), { code: "ENOENT" });
});

test("an installed offline OCR provider receives one page and loses access when disabled", async (t) => {
	const { host, root, write } = await fixture(t);
	await host.setAllowThirdParty(true);
	const src = join(root, "ocr");
	await write(src, {
		"package.json": {
			name: "p-ocr",
			version: "1.0.0",
			coursive: {
				id: "ocr",
				title: "OCR",
				summary: "离线识别",
				api: "^3.0.0",
				runtime: [{ kind: "pi", entry: "index.mjs" }],
				permissions: ["library.read"],
				provides: [{ service: "document.parse", version: "1.0.0" }],
				contributes: { actions: [{ id: "parse_page", title: "解析", permission: "library.read" }] },
			},
		},
		"index.mjs": `export function activate(c) {
   c.action("parse_page", async args => ({viewPatch:{patch:{page:args.page,markdown:Object.keys(args).sort().join(",")}}}));
  }`,
	});
	await install(host, `path:${src}`);
	const page = {
		page: 3,
		png: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=",
		version: "1.0.0",
	};
	assert.deepEqual(await host.parsePage("ocr", { ...page, source: "should not pass" }), {
		page: 3,
		markdown: "page,png",
	});
	await assert.rejects(host.parsePage("ocr", { ...page, version: "2.0.0" }), { status: 403 });
	await host.update("ocr", { enabled: false });
	await assert.rejects(host.parsePage("ocr", page), /未启用/);
});

test("card ink observers see only counts, lose access on revocation and stop on unload", async (t) => {
	const { host, root, write } = await fixture(t);
	await host.setAllowThirdParty(true);
	const signals = [];
	host.inkInterest = (active) => signals.push(active);
	await host.reload();
	assert.equal(signals.at(-1), false);
	const src = join(root, "observer");
	await write(src, {
		"package.json": {
			name: "p-observer",
			version: "1.0.0",
			coursive: {
				id: "observer",
				title: "Ink",
				summary: "笔迹摘要",
				api: "^3.0.0",
				runtime: [{ kind: "pi", entry: "index.mjs" }],
				permissions: ["library.read"],
				contributes: { actions: [{ id: "on_card_ink", title: "活动", permission: "library.read" }] },
			},
		},
		"index.mjs": `export function activate(c) {
   c.action("on_card_ink", async event => {globalThis.__lastInkEvent = event});
  }`,
	});
	t.after(() => delete globalThis.__lastInkEvent);
	await install(host, `path:${src}`);
	assert.equal(signals.at(-1), true);
	const event = {
		schema: "canvas.card.ink@1",
		scope: "a".repeat(64),
		timeout_ms: 200,
		traceId: "test",
		cards: [{ card_id: "w1", added: 2, erased: 1, last_active_ms: 10, points: [[0, 0]] }],
	};
	assert.equal((await host.emitCardInk(event)).observers, 1);
	assert.deepEqual(globalThis.__lastInkEvent.cards, [{ card_id: "w1", added: 2, erased: 1, last_active_ms: 10 }]);
	const granted = host.state.plugins.observer.granted;
	host.state.plugins.observer.granted = [];
	assert.equal((await host.emitCardInk(event)).observers, 0);
	host.state.plugins.observer.granted = granted;
	await host.update("observer", { enabled: false });
	assert.equal(signals.at(-1), false);
	assert.equal((await host.emitCardInk(event)).observers, 0);
});

test("v3 confirmation binds files and new grants, failed activation restores the previous runtime and disk", async (t) => {
	const { host, root, write } = await fixture(t);
	await host.setAllowThirdParty(true);
	const dir = join(root, "upgrade");
	const manifest = JSON.parse(await readFile(join(bundledPluginsDir, "_template", "package.json")));
	manifest.coursive.id = "upgrade";
	const ok = 'export function activate(c){ c.action("hello", async()=>({notification:{text:"old"}})) }';
	await write(dir, { "package.json": manifest, "index.mjs": ok });
	const source = "path:" + dir;
	await install(host, source);
	manifest.version = "0.2.0";
	manifest.coursive.permissions.push("library.write");
	await write(dir, { "package.json": manifest, "index.mjs": 'export function activate(){throw Error("blocked")} ' });
	const preview = await host.preview(source);
	assert.deepEqual(preview.update.added_permissions, ["library.write"]);
	await assert.rejects(host.confirm(preview.token), /再次确认/);
	await assert.rejects(host.confirm(preview.token, ["library.write"]), /blocked/);
	assert.equal((await host.view("upgrade")).version, "0.1.0");
	assert.equal((await host.bridgeAction("upgrade", "hello", {})).notification.text, "old");
	const disk = JSON.parse(await readFile(join(root, "data", "plugins.json")));
	assert.deepEqual(disk.plugins.upgrade.granted, ["library.read"]);
	const next = await host.preview(source);
	await writeFile(join(host.staged.get(next.token).dir, "index.mjs"), ok);
	await assert.rejects(host.confirm(next.token, ["library.write"]), /校验记录/);
	await write(dir, { "index.mjs": ok });
	const approved = await host.preview(source);
	assert.equal((await host.confirm(approved.token, ["library.write"])).version, "0.2.0");
});

test("indexed v3 package matches every file provided by the daemon before consent", async (t) => {
	const { createHash } = await import("node:crypto");
	const { host, root, write } = await fixture(t);
	const dir = join(root, "signed");
	const pkg = JSON.parse(await readFile(join(bundledPluginsDir, "_template", "package.json")));
	pkg.coursive.id = "signed";
	const code = await readFile(join(bundledPluginsDir, "_template", "index.mjs"), "utf8");
	await write(dir, { "package.json": pkg, "index.mjs": code });
	const files = {};
	for (const name of ["package.json", "index.mjs"])
		files[name] = createHash("sha256")
			.update(await readFile(join(dir, name)))
			.digest("hex");
	host.hostDaemon = async (method) => (method === "POST" ? { dir, files, token: "fixture", official: true } : {});
	const source = "index:signed@0.1.0";
	assert.equal((await install(host, source)).state, "enabled");
	await writeFile(join(dir, "index.mjs"), code + " ");
	await assert.rejects(host.preview(source), /校验记录/);
});

test("approved host and command scopes survive restart and cannot grow on disk or through a running handler", async (t) => {
	const { host, root } = await fixture(t);
	await host.setAllowThirdParty(true);
	const dir = join(root, "scoped");
	const manifest = {
		id: "scoped",
		title: "Scope",
		summary: "Scope",
		api: "^3.0.0",
		runtime: [{ kind: "pi", entry: "index.mjs" }],
		permissions: ["network", "exec"],
		hosts: ["one.example"],
		exec: ["first"],
	};
	const pack = () => ({ name: "scoped", version: "1.0.0", coursive: manifest });
	await write(dir, { "package.json": pack(), "index.mjs": "export function activate() {}" });
	await install(host, "path:" + dir);
	await host.init();
	const { scoped } = host.state.plugins;
	assert.deepEqual(scoped.hosts, ["one.example"]);
	assert.deepEqual(scoped.exec, ["first"]);
	const rec = host.loaded.get("scoped");
	rec.manifest.exec.push("second");
	rec.manifest.hosts.push("two.example");
	assert.throws(() => rec.coursive.spawn("second"), /命令/);
	await assert.rejects(rec.coursive.fetch("https://two.example"), /域名/);
	manifest.hosts.push("two.example");
	manifest.exec.push("second");
	await write(host.dirOf("scoped"), { "package.json": pack() });
	await host.reload();
	const view = await host.view("scoped");
	assert.equal(view.state, "needs_consent");
	assert.deepEqual(
		view.needs_permissions.map((p) => p.id),
		["network", "exec"],
	);
	assert.equal(host.loaded.get("scoped").mod, null);
	await assert.rejects(host.update("scoped", { grant: true }), /重新预览/);
	await write(dir, { "package.json": pack() });
	const preview = await host.preview("path:" + dir);
	assert.deepEqual(preview.update.added_permissions, ["network", "exec"]);
	await assert.rejects(host.confirm(preview.token, ["network"]), /再次确认/);
	await host.confirm(preview.token, ["network", "exec"]);
	await host.init();
	assert.deepEqual(host.state.plugins.scoped.hosts, manifest.hosts);
	assert.deepEqual(host.state.plugins.scoped.exec, manifest.exec);
	assert.equal((await host.view("scoped")).state, "enabled");
});

test("installed packages reject changed, missing, unrecorded and linked files before activation", async (t) => {
	const { host, root } = await fixture(t);
	await host.setAllowThirdParty(true);
	const src = join(root, "checked");
	const pkg = {
		name: "checked",
		version: "1.0.0",
		coursive: {
			id: "checked",
			title: "Checked",
			summary: "Local",
			api: "^3.0.0",
			runtime: [{ kind: "pi", entry: "index.mjs" }],
		},
	};
	const code = "export function activate() { globalThis.__checkedLoads++ }";
	globalThis.__checkedLoads = 0;
	t.after(() => delete globalThis.__checkedLoads);
	await write(src, { "package.json": pkg, "index.mjs": code, "helper.mjs": "export const n = 1" });
	await install(host, "path:" + src);
	const dir = host.dirOf("checked");
	const entry = join(dir, "index.mjs");
	const helper = join(dir, "helper.mjs");
	const verifyDenied = async () => {
		await host.reload();
		assert.equal((await host.view("checked")).state, "error");
		assert.equal(host.loaded.get("checked").mod, null);
		assert.equal(globalThis.__checkedLoads, 1);
	};
	await writeFile(entry, code + "\n// changed");
	await verifyDenied();
	await assert.rejects(host.update("checked", { grant: true }), /校验记录/);
	await writeFile(entry, code);
	await rm(helper);
	await verifyDenied();
	await symlink(join(src, "helper.mjs"), helper);
	await verifyDenied();
	await rm(helper);
	await writeFile(helper, "export const n = 1");
	await writeFile(join(dir, "extra"), "unrecorded");
	await verifyDenied();
	await rm(join(dir, "extra"));
	pkg.coursive.runtime[0].entry = "../outside.mjs";
	await write(dir, { "package.json": pkg });
	await verifyDenied();
	await writeFile(join(dir, "package.json"), await readFile(join(src, "package.json")));
	await rename(dir, dir + ".moved");
	await symlink(dir + ".moved", dir, "dir");
	await verifyDenied();
	await rm(dir);
	await rename(dir + ".moved", dir);
	delete host.state.plugins.checked.files;
	await verifyDenied();
});

test("runtime upgrades require consent, restore failed activations and refuse downgrades", async (t) => {
	const { host, root } = await fixture(t);
	await host.setAllowThirdParty(true);
	const dir = join(root, "legacy");
	const manifest = pkg({
		id: "legacy",
		runtime: [{ kind: "pi", entry: "index.mjs" }],
		permissions: [],
		settings: { type: "object", properties: { note: { type: "string", title: "Note" } } },
	});
	const code = "export function activate() {}";
	await write(dir, { "package.json": manifest, "index.mjs": code });
	const src = "path:" + dir;
	await install(host, src);
	await host.update("legacy", { settings: { note: "keep" } });
	manifest.version = "1.1.0";
	manifest.coursive.permissions.push("library.read");
	await write(dir, { "package.json": manifest, "index.mjs": "throw Error('broken legacy')" });
	const preview = await host.preview(src);
	assert.deepEqual(preview.update.added_permissions, ["library.read"]);
	await assert.rejects(host.confirm(preview.token), /再次确认/);
	await assert.rejects(host.confirm(preview.token, ["library.read"]), /broken legacy/);
	await host.init();
	assert.equal((await host.view("legacy")).state, "enabled");
	assert.deepEqual(host.state.plugins.legacy.granted, []);
	assert.equal(await readFile(join(host.dirOf("legacy"), "index.mjs"), "utf8"), code);
	for (const version of ["0.9.9", "1.0.0-beta.2"]) {
		await write(dir, { "package.json": pkg({ id: "legacy" }, { version }) });
		await assert.rejects(host.preview(src), /降级/);
		assert.equal(host.state.plugins.legacy.settings.note, "keep");
	}
});

test("interrupted package replacement restores only the committed hashes and retires stale copies", async (t) => {
	const { host, root } = await fixture(t);
	await host.setAllowThirdParty(true);
	const src = join(root, "recovery");
	await write(src, { "package.json": pkg({ id: "recovery" }) });
	await install(host, "path:" + src);
	const target = host.dirOf("recovery");
	const backup = target + ".old-" + "c".repeat(24);
	await rename(target, backup);
	await host.init();
	assert.equal((await host.view("recovery")).state, "enabled");
	await rename(target, backup);
	await write(target, { "package.json": pkg({ id: "recovery" }, { version: "9.0.0" }) });
	await host.init();
	assert.equal((await host.view("recovery")).version, "1.0.0");
	await write(backup, { "package.json": pkg({ id: "recovery" }, { version: "0.8.0" }) });
	await mkdir(target + ".old-keep");
	await install(host, "path:" + src);
	await assert.rejects(stat(backup), { code: "ENOENT" });
	assert.ok((await stat(target + ".old-keep")).isDirectory());
	await rename(target, backup);
	await writeFile(join(backup, "extra"), "mismatch");
	await host.init();
	assert.equal((await host.view("recovery")).state, "error");
	await assert.rejects(stat(target), { code: "ENOENT" });
});

test("study assist is one-shot, approval bound and unavailable to ordinary actions", async (t) => {
	const { host, root, write } = await fixture(t);
	await host.setAllowThirdParty(true);
	const { studyAssist } = await import("./study-assist.mjs");
	const requests = [];
	const pipeline = {
		visionModel: async () => ({ id: "test" }),
		runtime: {
			completeSimple: async (_, ctx) => {
				requests.push(ctx.messages[0].content);
				return { content: [{ type: "text", text: "graded" }] };
			},
		},
	};
	host.assist = (data, signal) => studyAssist(pipeline, data, signal);
	const manifest = JSON.parse(await readFile(join(bundledPluginsDir, "_template", "package.json")));
	manifest.coursive.permissions.push("library.write");
	manifest.coursive.contributes.actions.push({ id: "grade", title: "Grade", write: true, permission: "library.write" });
	const dir = join(root, "study");
	await write(dir, {
		"package.json": manifest,
		"index.mjs": `
		export function activate(c){
			c.action("hello",async (_,context)=>({notification:{text:typeof context.assist}}));
			c.action("grade",async (_,context)=>{
				const text=await context.assist();
				try {await context.assist();} catch {return {notification:{text}};}
				throw Error("unexpected second call");
			});
		}`,
	});
	await install(host, "path:" + dir);
	const args = { study_request: { prompt: "Read this sample", png: "iVBORw0KGgoAAA==", other: "ignored" } };
	assert.equal((await host.bridgeAction("template", "hello", { args })).notification.text, "undefined");
	await assert.rejects(host.bridgeAction("template", "grade", { args }), /批准/);
	assert.equal(requests.length, 0);
	const result = await host.bridgeAction("template", "grade", { args, approved: "test-approval" });
	assert.equal(result.notification.text, "graded");
	assert.deepEqual(requests, [
		[
			{ type: "text", text: "Read this sample" },
			{ type: "image", mimeType: "image/png", data: args.study_request.png },
		],
	]);
});

test("duplicate registrations reject only the offending activation", async (t) => {
	const { host, bundled, write } = await fixture(t);
	await install(host, "bundled:demo");
	for (const entry of [
		'export function activate(c) { c.action("same", () => 1); c.action("same", () => 2); }',
		'export default function(pi) { for(let i=0;i<2;i++) pi.registerTool({name:"same", parameters:{type:"object"}, execute:async()=>({})}); }',
	]) {
		await write(join(bundled, "broken"), { "index.mjs": entry });
		await assert.rejects(install(host, "bundled:broken"), /重复.*same/);
		assert.equal(host.state.plugins.broken, undefined);
		assert.equal((await host.runAction("demo", "hello", { name: "still here" })).toast, "hi still here");
	}
	await host.close();
});

test("an interrupted action leaves the next host able to revoke the plugin and load its peers", async (t) => {
	const { host, root, bundled, write } = await fixture(t);
	await install(host, "bundled:demo");
	await write(join(bundled, "broken"), {
		"index.mjs": 'export function activate(c) { c.action("interrupt", () => globalThis.interruptFixture()); }',
	});
	await install(host, "bundled:broken");
	await host.close();

	// Kill only a throwaway host in the middle of a registered action. Do
	// not run the normal close path or carry application credentials across.
	const moduleURL = new URL("./plugins.mjs", import.meta.url).href;
	const child = spawnSync(
		process.execPath,
		[
			"--input-type=module",
			"--eval",
			`
		import { PluginHost } from ${JSON.stringify(moduleURL)};
		const host = new PluginHost({dataDir:"data", libraryRoot:"lib", bundledDir:"bundled", daemon:async()=>({})});
		globalThis.interruptFixture = () => process.exit(86);
		await host.init();
		await host.runAction("broken", "interrupt", {});
	`,
		],
		{
			cwd: root,
			encoding: "utf8",
			timeout: 15000,
			env: { HOME: root, USERPROFILE: root, TMPDIR: root, SystemRoot: process.env.SystemRoot },
		},
	);
	assert.equal(child.status, 86, child.error?.message ?? child.stderr);
	const restarted = new PluginHost({
		dataDir: join(root, "data"),
		libraryRoot: join(root, "lib"),
		bundledDir: bundled,
		daemon: async () => ({}),
	});
	t.after(() => restarted.close());
	await restarted.init();
	assert.equal((await restarted.update("broken", { enabled: false })).state, "disabled");
	await assert.rejects(restarted.runAction("broken", "interrupt", {}));
	assert.equal((await restarted.runAction("demo", "hello", { name: "again" })).toast, "hi again");
});

test("an unreadable plugin snapshot stays intact after failed initialization and saves", async (t) => {
	const { root, bundled } = await fixture(t);
	const dataDir = join(root, "data");
	const snapshot = join(dataDir, "plugins.json");
	for (const raw of ['{"private-marker":', "null", '{"plugins":[]}', '{"allow_third_party":"yes"}']) {
		await writeFile(snapshot, raw);
		const next = new PluginHost({
			dataDir,
			libraryRoot: join(root, "lib"),
			bundledDir: bundled,
			daemon: async () => ({}),
		});
		await assert.rejects(next.init(), { message: /plugins\.json/ });
		await assert.rejects(next.save(), { message: /plugins\.json/ });
		assert.equal(await readFile(snapshot, "utf8"), raw);
	}
});

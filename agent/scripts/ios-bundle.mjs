import { build, transform } from "esbuild";
import { builtinModules, createRequire } from "node:module";
import { cp, mkdir, readdir, readFile, writeFile } from "node:fs/promises";
import { existsSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const require = createRequire(import.meta.url);
const root = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const out = resolve(process.argv[2] ?? join(root, "dist/ios"));
const runtime = join(root, "node_modules/unenv/dist/runtime/node");
const pi = dirname(fileURLToPath(import.meta.resolve("@earendil-works/pi-coding-agent")));
const builtin = new Set(builtinModules.map((m) => m.replace(/^node:/, "")));
const sdk = {
	createAgentSession: "core/sdk.js",
	createExtensionRuntime: "core/extensions/loader.js",
	DefaultResourceLoader: "core/resource-loader.js",
	SessionManager: "core/session-manager.js",
	SettingsManager: "core/settings-manager.js",
	ModelRuntime: "core/model-runtime.js",
	readStoredCredential: "core/auth-storage.js",
};
const shims = {
	fs: "fs",
	"fs/promises": "fs-promises",
	async_hooks: "async-context",
	os: "os",
	crypto: "crypto",
	readline: "readline",
	http: "server",
	worker_threads: "worker-threads",
	undici: "undici",
	string_decoder: "string-decoder",
	module: "modules",
	"proper-lockfile": "lock",
	jiti: "desktop-services",
	"cross-spawn": "desktop-services",
	"@earendil-works/pi-tui": "term",
};
const local = (module) => join(root, "ios", module + ".mjs");
const plugin = {
	name: "webkit-host",
	setup(b) {
		b.onResolve({ filter: /.*/ }, (args) => {
			const spec = args.path.replace(/^node:/, "");
			if (spec === "@earendil-works/pi-coding-agent") return { path: "sdk", namespace: "ios" };
			if (
				args.importer.startsWith(root + "/src/") &&
				/^\.\/(antigravity-cli|desk-acp|chatgpt-login)\.mjs$/.test(spec)
			)
				return { path: local("desktop-services") };
			if (args.importer === join(root, "src/plugins.mjs") && spec === "./plugin-module.mjs")
				return { path: local("plugin-module") };
			if (args.importer.endsWith("/extensions/virtual-modules.js") && spec === "../../index.js")
				return { path: "sdk", namespace: "ios" };
			if (spec === "coursive-tui-colors" || spec === "coursive-tui-oklab") {
				return {
					path: join(
						root,
						"node_modules/@earendil-works/pi-tui/dist",
						spec.endsWith("colors") ? "colors.js" : "oklab.js",
					),
				};
			}
			if (spec in shims) return { path: local(shims[spec]) };
			if (spec === "events") return { path: require.resolve("events/") };
			if (spec === "buffer") return { path: require.resolve("buffer/") };
			if (spec === "path" || spec === "path/posix") return { path: require.resolve("path-browserify") };
			if (builtin.has(spec) || args.path.startsWith("node:")) {
				const path = join(runtime, spec + ".mjs");
				if (!existsSync(path)) throw new Error("Missing browser adapter for " + spec);
				return { path };
			}
		});
		b.onLoad({ filter: /.*/, namespace: "ios" }, () => ({
			contents: Object.entries(sdk)
				.map(([binding, file]) => "export {" + binding + "} from " + JSON.stringify(join(pi, file)))
				.join("\n"),
			resolveDir: root,
		}));
	},
};
await mkdir(out, { recursive: true });
const result = await build({
	entryPoints: {
		"ios-host.bundle": local("boot"),
		view: local("view"),
		"codemode-worker": local("codemode-worker"),
	},
	outdir: out,
	absWorkingDir: root,
	bundle: true,
	format: "esm",
	platform: "browser",
	target: ["safari15"],
	supported: { "top-level-await": true },
	write: false,
	define: {
		COURSIVE_TEST_BUNDLE: String(process.env.COURSIVE_TEST_BUNDLE === "1"),
		"import.meta.url": JSON.stringify("file:///bundled/src/host.mjs"),
		"process.env.NODE_ENV": JSON.stringify("production"),
	},
	minify: true,
	legalComments: "eof",
	plugins: [plugin],
	metafile: true,
	logLimit: 0,
});
// Bundling first moves host.mjs top-level awaits into its deferred module
// initializer. Lower those continuations as well as tool handlers for Zone.
for (const file of result.outputFiles) {
	const compiled = await transform(file.text, {
		format: "esm",
		target: "safari15",
		supported: { "async-await": false, "async-generator": false },
		minify: true,
		legalComments: "eof",
	});
	await writeFile(file.path, compiled.code);
}
await cp(local("view").replace(/view\.mjs$/, "host.html"), join(out, "host.html"));
await cp(require.resolve("quickjs-wasi/quickjs.wasm"), join(out, "quickjs.wasm"));
await cp(join(root, "plugins/catalog.json"), join(out, "plugins/catalog.json"), { recursive: true });
await cp(join(root, "skills"), join(out, "skills"), { recursive: true });
await cp(join(pi, "../package.json"), join(out, "package.json"));
const { MODELS } = await import(join(root, "node_modules/@earendil-works/pi-ai/dist/models.generated.js"));
const origins = {};
for (const [provider, models] of Object.entries(MODELS)) {
	const trusted = new Set();
	for (const model of Object.values(models)) {
		if (!URL.canParse(model.baseUrl)) continue;
		const url = new URL(model.baseUrl);
		if (url.protocol === "https:" && !url.hostname.includes("{")) trusted.add(url.origin);
	}
	if (trusted.size) origins[provider] = [...trusted].sort();
}
await writeFile(join(out, "provider-origins.json"), JSON.stringify(origins));
console.log("Bundled shared host from", Object.keys(result.metafile.inputs).length, "modules");

// Ship the package notices alongside the JavaScript generated from them.
const packages = new Set();
for (const input of Object.keys(result.metafile.inputs)) {
	const tail = input.split("node_modules/").at(-1);
	if (tail === input) continue;
	const parts = tail.split("/");
	const pkg = parts[0].startsWith("@") ? parts.slice(0, 2).join("/") : parts[0];
	packages.add(input.slice(0, input.length - tail.length) + pkg);
}
const notices = [];
for (const dir of [...packages].sort()) {
	const base = join(root, dir);
	const manifest = JSON.parse(await readFile(join(base, "package.json"), "utf8"));
	const texts = [];
	for (const name of await readdir(base)) {
		if (/^(?:LICEN[CS]E|COPYING|NOTICE)(?:[.-].*)?$/i.test(name)) {
			const content = await readFile(join(base, name), "utf8").catch((e) => {
				if (e.code !== "EISDIR") throw e;
				return "";
			});
			if (content.trim()) texts.push(content.trim());
		}
	}
	notices.push(
		manifest.name +
			" " +
			manifest.version +
			" — " +
			(manifest.license ?? "See package notices") +
			"\n" +
			texts.join("\n"),
	);
}
await writeFile(join(out, "THIRD-PARTY-NOTICES.txt"), notices.join("\n\n"));

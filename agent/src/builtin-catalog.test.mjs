import assert from "node:assert/strict";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test, { after, beforeEach } from "node:test";
import { AGY_PROVIDER_ID, parseAgyModels, registerAntigravityCliProvider } from "./antigravity-cli.mjs";

const dir = await mkdtemp(join(tmpdir(), "coursive-pi-catalog-"));
const env = process.env;
process.env = { ...env, AGENT_DATA_DIR: dir };
const { ModelPipeline } = await import("./models.mjs");
after(async () => {
	process.env = env;
	await rm(dir, { recursive: true, force: true });
});

const save = (name, data) => writeFile(join(dir, name + ".json"), JSON.stringify(data));
const modified = "Fri, 01 Jan 2100 00:00:00 GMT";
const baseUrls = {
	openai: "https://api.openai.com/v1",
	anthropic: "https://api.anthropic.com",
	google: "https://generativelanguage.googleapis.com/v1beta",
};
const cached = (provider) => ({
	models: [{ provider, id: "cached", baseUrl: baseUrls[provider] }],
	lastModified: Date.parse(modified),
	checkedAt: 0,
	etag: '"cached"',
});
const catalog = (id, fields = {}) =>
	Response.json([{ id, baseUrl: baseUrls.openai, ...fields }], {
		headers: { "last-modified": modified, etag: '"new"' },
	});
const account = { type: "oauth", access: "fixture", refresh: "fixture", expires: Date.now() + 3600000 };

beforeEach(async () => {
	// Keep ambient provider credentials out of the real SDK's auth checks.
	process.env = { AGENT_DATA_DIR: dir, AGENT_DISABLE_AGY_CLI: "1", HOME: dir, USERPROFILE: dir };
	await Promise.all(["keys", "auth", "provider-access", "models-store", "models"].map((name) => save(name, {})));
});

function fixture(t, request) {
	const fetch = t.mock.method(globalThis, "fetch", request);
	const pipeline = new ModelPipeline({ piDir: dir });
	t.after(() => pipeline.close());
	// Observe the background promise without timers or polling the filesystem.
	const refresh = t.mock.method(pipeline, "refreshBuiltinCatalog");
	const changes = [];
	pipeline.onChange(() => changes.push(pipeline.runtime.getModel("openai", "cached")));
	return { pipeline, changes, fetch, background: () => refresh.mock.calls.at(-1)?.result };
}

test("startup publishes cached models before the network, then only notifies on a changed list", async (t) => {
	await save("keys", { openai: "fixture-key" });
	await save("auth", { openai: account });
	await save("provider-access", { openai: "api_key" });
	await save("models-store", { openai: cached("openai") });
	const started = Promise.withResolvers();
	const response = Promise.withResolvers();
	const { pipeline, changes, fetch, background } = fixture(t, async (url, options) => {
		started.resolve({ url, headers: new Headers(options.headers) });
		return response.promise;
	});
	await pipeline.init();
	const { url, headers } = await started.promise;
	assert.equal(url.origin + url.pathname, "https://pi.dev/api/models/providers/openai");
	assert.equal(headers.get("if-none-match"), '"cached"');
	assert.equal(headers.has("authorization"), false);
	const models = async () => (await pipeline.describe()).providers.find((p) => p.id === "openai").models;
	assert.ok((await models()).some((m) => m.id === "cached" && m.available));
	assert.equal(changes.length, 1);
	assert.equal(changes[0]?.id, "cached");
	response.resolve(catalog("gpt-6.4-test"));
	await background();
	assert.ok((await models()).some((m) => m.id === "gpt-6.4-test" && m.available));
	assert.equal((await pipeline.runtime.getAuth("openai")).auth.apiKey, "fixture-key");
	assert.equal(changes.length, 2);
	await pipeline.refreshBuiltinCatalog();
	assert.equal(fetch.mock.callCount(), 1);
	fetch.mock.mockImplementation(async () => new Response(null, { status: 304 }));
	await pipeline.refreshBuiltinCatalog({ force: true });
	assert.equal(fetch.mock.callCount(), 2);
	assert.equal(fetch.mock.calls[1].arguments[1].headers["if-none-match"], '"new"');
	assert.equal(changes.length, 2);
	fetch.mock.mockImplementation(async () => catalog("gpt-manual"));
	await pipeline.refreshBuiltinCatalog({ force: true });
	assert.ok((await models()).some((m) => m.id === "gpt-manual" && m.available));
	assert.equal(changes.length, 3);
});

test("offline restores stored account and API key catalogs without contacting Pi, even on force", async (t) => {
	process.env.PI_OFFLINE = "1";
	await save("keys", { openai: "dormant", anthropic: "fixture" });
	await save("auth", { openai: account, google: { type: "api_key", key: "stored" } });
	const ids = ["openai", "anthropic", "google"];
	await save("models-store", Object.fromEntries(ids.map((id) => [id, cached(id)])));
	const { pipeline, changes, fetch, background } = fixture(t, async () => catalog("unexpected"));
	await pipeline.init();
	await background();
	await pipeline.refreshBuiltinCatalog({ force: true });
	assert.equal(fetch.mock.callCount(), 0);
	assert.equal(changes.length, 1);
	for (const id of ids) assert.ok(pipeline.runtime.getModel(id, "cached"), id);
	assert.equal((await pipeline.runtime.getAuth("openai")).source, "OAuth");
});

test("a custom endpoint reusing a built-in ID skips both cache restoration and public refresh", async (t) => {
	const baseUrl = "https://custom.example/v1";
	await save("models", {
		providers: { anthropic: { baseUrl, api: "anthropic-messages", apiKey: "fixture", models: [{ id: "local" }] } },
	});
	await save("keys", { anthropic: "fixture" });
	await save("models-store", { anthropic: cached("anthropic") });
	const { pipeline, fetch, background } = fixture(t, async () =>
		catalog("unexpected", { baseUrl: baseUrls.anthropic }),
	);
	await pipeline.init();
	assert.equal(pipeline.runtime.getModel("anthropic", "cached"), undefined);
	await background();
	await pipeline.refreshBuiltinCatalog({ force: true });
	assert.equal(fetch.mock.callCount(), 0);
	assert.equal(pipeline.runtime.getModel("anthropic", "unexpected"), undefined);
	assert.equal(pipeline.runtime.getModel("anthropic", "local").baseUrl, baseUrl);
});

test("cached and live catalogs cannot redirect built-in credentials", async (t) => {
	await save("keys", { openai: "fixture-key" });
	const models = (source) => [
		{ provider: "openai", id: source, baseUrl: "https://api.openai.com/v2" },
		{ provider: "openai", id: source + "-foreign", baseUrl: "https://evil.example/v1" },
		{ provider: "openai", id: source + "-invalid", baseUrl: "not a URL" },
	];
	await save("models-store", { openai: { ...cached("openai"), models: models("stored") } });
	const response = Promise.withResolvers();
	const { pipeline, background } = fixture(t, async () => response.promise);
	await pipeline.init();
	const runtime = pipeline.runtime;
	async function check(source) {
		const available = await runtime.getAvailable("openai");
		const [valid, ...blocked] = models(source);
		assert.ok(available.some((m) => m.id === valid.id));
		assert.equal((await runtime.getAuth(runtime.getModel("openai", valid.id))).auth.apiKey, "fixture-key");
		for (const model of blocked) {
			assert.equal(runtime.getModel("openai", model.id), undefined);
			assert.ok(!available.some((m) => m.id === model.id));
			await assert.rejects(runtime.getAuth(model), { status: 400 });
		}
	}
	await check("stored");
	response.resolve(Response.json(models("live"), { headers: { "last-modified": modified } }));
	await background();
	await check("live");
});

test("metadata changes notify once for the same model ID, identical catalogs and 304s stay quiet", async (t) => {
	await save("keys", { openai: "fixture-key" });
	const metadata = { contextWindow: 128000, cost: { input: 1, output: 2 } };
	const { pipeline, changes, fetch, background } = fixture(t, async () => catalog("cached", metadata));
	await pipeline.init();
	await background();
	assert.equal(changes.length, 2);
	metadata.contextWindow = 256000;
	await pipeline.refreshBuiltinCatalog({ force: true });
	assert.equal(changes.length, 3);
	assert.equal(changes.at(-1).contextWindow, 256000);
	metadata.cost.input = 3;
	await pipeline.refreshBuiltinCatalog({ force: true });
	assert.equal(changes.length, 4);
	assert.equal(changes.at(-1).cost.input, 3);
	await pipeline.refreshBuiltinCatalog({ force: true });
	fetch.mock.mockImplementation(async () => new Response(null, { status: 304 }));
	await pipeline.refreshBuiltinCatalog({ force: true });
	assert.equal(fetch.mock.callCount(), 5);
	assert.equal(changes.length, 4);
});

test("concurrent forced refreshes wait for the same publication", async (t) => {
	await save("keys", { openai: "fixture-key" });
	await save("models-store", { openai: { ...cached("openai"), checkedAt: Date.now() } });
	const started = Promise.withResolvers();
	const response = Promise.withResolvers();
	const { pipeline, fetch, background, changes } = fixture(t, async () => {
		started.resolve();
		await response.promise;
		return catalog("manual");
	});
	await pipeline.init();
	await background();
	const sync = async () => {
		await pipeline.refreshBuiltinCatalog({ force: true });
		assert.ok(pipeline.runtime.getModel("openai", "manual"));
	};
	const first = sync();
	await started.promise;
	const second = sync();
	response.resolve();
	await Promise.all([first, second]);
	assert.equal(fetch.mock.callCount(), 1);
	assert.equal(changes.length, 2);
});

test("failed refresh preserves OAuth isolation and never activates a dormant paid key", async (t) => {
	await save("auth", { openai: account });
	await save("keys", { openai: "dormant" });
	await save("models-store", { openai: cached("openai") });
	const { pipeline, changes, fetch, background } = fixture(t, async () => new Response(null, { status: 503 }));
	await pipeline.init();
	await background();
	assert.ok(fetch.mock.callCount() > 0);
	assert.ok(pipeline.runtime.getModel("openai", "cached"));
	assert.equal(changes.length, 1);
	fetch.mock.mockImplementation(async () => catalog("gpt-6.4-test"));
	await pipeline.refreshBuiltinCatalog({ force: true });
	assert.equal(changes.length, 2);
	const model = pipeline.runtime.getModel("openai", "gpt-6.4-test");
	assert.equal((await pipeline.runtime.getAuth(model)).source, "OAuth");
	await assert.rejects(pipeline.runtime.getAuth(model, { apiKey: "dormant" }), { status: 401 });
});

test("signed-out OpenAI, private catalogs and custom endpoints never participate in public refresh", async (t) => {
	await save("provider-access", { openai: "signed_out" });
	await save("auth", { openai: account });
	await save("keys", { openai: "dormant", openrouter: "fixture", radius: "fixture" });
	await save("models-store", { openai: cached("openai"), google: cached("google") });
	await save("models", {
		providers: {
			custom: {
				api: "openai-completions",
				apiKey: "fixture",
				baseUrl: "https://example.test",
				models: [{ id: "demo" }],
			},
		},
	});
	const { pipeline, fetch, background } = fixture(t, async () => catalog("unexpected"));
	await pipeline.init();
	await background();
	await pipeline.refreshBuiltinCatalog({ force: true });
	assert.equal(fetch.mock.callCount(), 0);
	assert.equal(pipeline.runtime.getModel("openai", "cached"), undefined);
	assert.equal(pipeline.runtime.getModel("google", "cached"), undefined);
	assert.equal((await pipeline.runtime.getAvailable("openai")).length, 0);
	await assert.rejects(pipeline.runtime.getAuth("openai"), { status: 401 });
	assert.ok(pipeline.runtime.getModel("custom", "demo"));
});

test("CLI registration cannot cancel a public catalog request or restore signed-out OpenAI", async (t) => {
	await save("provider-access", { openai: "signed_out" });
	await save("keys", { anthropic: "fixture" });
	await save("models-store", { openai: cached("openai") });
	await save("agy-models", { checkedAt: Date.now(), models: parseAgyModels("cli-demo\tCLI Demo") });
	const started = Promise.withResolvers();
	const response = Promise.withResolvers();
	const { pipeline, background } = fixture(t, async (_url, { signal }) => {
		started.resolve(signal);
		return response.promise;
	});
	await pipeline.init();
	const signal = await started.promise;
	const runtime = pipeline.runtime;
	const refresh = t.mock.method(runtime, "refresh");
	await registerAntigravityCliProvider(runtime, { dataDir: dir, env: { AGY_PATH: process.execPath } });
	await refresh.mock.calls[0].result;
	assert.ok(runtime.getModel(AGY_PROVIDER_ID, "cli-demo"));
	assert.equal(runtime.getModel("openai", "cached"), undefined);
	assert.equal(signal.aborted, false);
	response.resolve(catalog("new-claude", { baseUrl: baseUrls.anthropic }));
	await background();
	assert.ok(runtime.getModel("anthropic", "new-claude"));
});

test("rebuild and close abort outstanding requests before a stale catalog can publish", async (t) => {
	await save("keys", { anthropic: "fixture" });
	let started = Promise.withResolvers();
	const stale = Promise.withResolvers();
	const { pipeline, changes, background } = fixture(t, async (_url, { signal }) => {
		started.resolve(signal);
		return stale.promise;
	});
	await pipeline.init();
	const first = await started.promise;
	const previous = background();
	started = Promise.withResolvers();
	const rebuilding = pipeline.rebuild();
	assert.ok(first.aborted);
	await rebuilding;
	const second = await started.promise;
	assert.equal(second.aborted, false);
	pipeline.close();
	assert.ok(second.aborted);
	stale.resolve(catalog("stale", { baseUrl: baseUrls.anthropic }));
	await Promise.all([previous, background()]);
	assert.equal(changes.length, 2);
	assert.equal(pipeline.runtime.getModel("anthropic", "stale"), undefined);
	assert.deepEqual(JSON.parse(await readFile(join(dir, "models-store.json"))), {});
});

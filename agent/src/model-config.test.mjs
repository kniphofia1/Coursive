import assert from "node:assert/strict";
import { chmod, mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test, { after, beforeEach } from "node:test";

const dir = await mkdtemp(join(tmpdir(), "coursive-model-config-"));
after(() => rm(dir, { recursive: true, force: true }));
process.env.AGENT_DATA_DIR = dir;
process.env.PI_OFFLINE = "1";
const { ModelPipeline } = await import("./models.mjs");
const prefsFile = join(dir, "assistant.json");
beforeEach(async () => {
	await Promise.all(
		[
			"auth.json",
			"provider-access.json",
			"assistant.json",
			"model-choice.json",
			"models.json",
			"keys.json",
			"provider-links.json",
		].map((name) => rm(join(dir, name), { recursive: true, force: true })),
	);
});

test("a failed preference publication cannot change the active approval mode", async () => {
	const pipeline = new ModelPipeline();
	const notifications = [];
	pipeline.onChange(() => notifications.push(pipeline.prefs.approval));
	await pipeline.setPrefs({ approval: "ask" });
	if (process.platform !== "win32" && process.getuid?.() !== 0) {
		await chmod(dir, 0o500);
		try {
			await assert.rejects(pipeline.setPrefs({ approval: "auto" }), { code: "EACCES" });
			assert.equal(JSON.parse(await readFile(prefsFile, "utf8")).approval, "ask");
			assert.equal(pipeline.prefs.approval, "ask");
			assert.deepEqual(notifications, ["ask"]);
		} finally {
			await chmod(dir, 0o700);
		}
	}
	await rm(prefsFile);
	await mkdir(prefsFile);
	try {
		await assert.rejects(pipeline.setPrefs({ approval: "auto" }));
		assert.equal(pipeline.prefs.approval, "ask");
		assert.deepEqual(notifications, ["ask"]);
	} finally {
		await rm(prefsFile, { recursive: true });
	}
});

test("preference patches retain synced and unknown fields and refuse malformed data", async () => {
	const pipeline = new ModelPipeline();
	await writeFile(prefsFile, JSON.stringify({ provider: "remote", approval: "ask", futureSetting: [3] }));
	await Promise.all([pipeline.setPrefs({ model: "one" }), pipeline.setPrefs({ persona: "examples" })]);
	assert.deepEqual(pipeline.prefs.futureSetting, [3]);
	assert.equal(pipeline.prefs.provider, "remote");
	assert.equal(pipeline.prefs.model, "one");
	assert.equal(pipeline.prefs.persona, "examples");
	assert.deepEqual(JSON.parse(await readFile(prefsFile, "utf8")), {
		approval: "ask",
		futureSetting: [3],
		persona: "examples",
	});
	assert.deepEqual(JSON.parse(await readFile(join(dir, "model-choice.json"), "utf8")), {
		version: 1,
		provider: "remote",
		model: "one",
		vision: "",
	});
	for (const bytes of ["broken config fixture", "[]", "null"]) {
		await writeFile(prefsFile, bytes);
		await assert.rejects(pipeline.setPrefs({ approval: "auto" }), (e) => !e.message.includes("broken config fixture"));
		assert.equal(await readFile(prefsFile, "utf8"), bytes);
		assert.equal(pipeline.prefs.approval, "ask");
	}
	await writeFile(prefsFile, "{}");
	await pipeline.setPrefs({ approval: "ask" });
	assert.equal(pipeline.prefs.approval, "ask");
});

test("missing preferences use the default; damaged startup preferences require approval", async () => {
	await rm(prefsFile, { force: true });
	const pipeline = new ModelPipeline();
	pipeline.rebuild = async () => {};
	await pipeline.init();
	assert.equal(pipeline.prefs.approval, "auto");
	for (const bytes of ["{", "null", '{"approval":"unexpected"}']) {
		await writeFile(prefsFile, bytes);
		await pipeline.init();
		assert.equal(pipeline.prefs.approval, "ask");
		assert.equal(await readFile(prefsFile, "utf8"), bytes);
		await assert.rejects(pipeline.setPrefs({ persona: "test" }));
	}
	await pipeline.setPrefs({ approval: "ask" });
	assert.equal(JSON.parse(await readFile(prefsFile, "utf8")).approval, "ask");
});

test("provider mutations keep independent credentials and endpoints in submission order", async () => {
	const pipeline = new ModelPipeline();
	pipeline.rebuild = async () => {};
	pipeline.catalog.lookup = async () => ({});
	const endpoint = (id) => ({
		id,
		api: "openai-completions",
		baseUrl: "http://localhost:9",
		models: [{ id: "demo" }],
		catalogId: id,
	});
	await Promise.all([
		pipeline.upsertProvider(endpoint("one")),
		pipeline.upsertProvider(endpoint("two")),
		pipeline.setKey("one", "fixture-one"),
		pipeline.setKey("two", "fixture-two"),
	]);
	const read = async (name) => JSON.parse(await readFile(join(dir, name), "utf8"));
	assert.deepEqual(Object.keys((await read("models.json")).providers).sort(), ["one", "two"]);
	assert.deepEqual(Object.keys(await read("provider-links.json")).sort(), ["one", "two"]);
	assert.deepEqual(await read("keys.json"), { one: "fixture-one", two: "fixture-two" });
	await Promise.all([pipeline.removeProvider("one"), pipeline.upsertProvider(endpoint("three"))]);
	assert.deepEqual(Object.keys((await read("models.json")).providers).sort(), ["three", "two"]);
	assert.deepEqual(await read("keys.json"), { two: "fixture-two" });
});

test("a failed catalog lookup does not publish an orphan link", async () => {
	const pipeline = new ModelPipeline();
	const linksPath = join(dir, "provider-links.json");
	await writeFile(linksPath, "{}");
	pipeline.catalog.lookup = async () => {
		throw new Error("fixture offline");
	};
	await assert.rejects(
		pipeline.upsertProvider({
			id: "offline",
			api: "openai-completions",
			baseUrl: "http://localhost:9",
			models: [{ id: "missing" }],
			catalogId: "fixture",
		}),
		/fixture offline/,
	);
	assert.equal(await readFile(linksPath, "utf8"), "{}");
});

test("removing a provider leaves all files intact if any required input is damaged", async () => {
	const pipeline = new ModelPipeline();
	pipeline.rebuild = async () => {};
	const saved = {
		"models.json": '{"providers":{"sample":{}}}',
		"provider-links.json": '{"sample":{}}',
		"keys.json": "[",
	};
	for (const [name, bytes] of Object.entries(saved)) await writeFile(join(dir, name), bytes);
	await assert.rejects(pipeline.removeProvider("sample"));
	for (const [name, bytes] of Object.entries(saved)) assert.equal(await readFile(join(dir, name), "utf8"), bytes);
});

test("Pi import restores exact credentials and model bytes after a later preferences failure, then retries", async () => {
	const piDir = await mkdtemp(join(dir, "pi-"));
	const pipeline = new ModelPipeline({ piDir });
	let rebuilds = 0;
	pipeline.rebuild = async () => {
		rebuilds++;
	};
	const files = { "models.json": '{ "providers": {} }\n', "keys.json": '{ "other": "keep-fixture" }\n' };
	for (const [name, bytes] of Object.entries(files)) await writeFile(join(dir, name), bytes);
	await writeFile(join(piDir, "models.json"), '{"providers":{"new":{"api":"openai-completions"}}}');
	await writeFile(join(piDir, "auth.json"), '{"new":{"type":"api_key","key":"fixture"}}');
	await writeFile(join(piDir, "settings.json"), '{"defaultProvider":"new","defaultModel":"example"}');
	await writeFile(prefsFile, "bad prefs");
	await assert.rejects(pipeline.importPiCli(), /assistant.json/);
	assert.equal(rebuilds, 0);
	for (const [name, bytes] of Object.entries(files)) assert.equal(await readFile(join(dir, name), "utf8"), bytes);
	await writeFile(prefsFile, '{"approval":"ask"}');
	assert.deepEqual(await pipeline.importPiCli(), { providers: 1, keys: 1 });
	assert.equal(rebuilds, 1);
	assert.equal(pipeline.prefs.provider, "new");
	assert.equal(pipeline.prefs.approval, "ask");
	assert.deepEqual(JSON.parse(await readFile(join(dir, "keys.json"), "utf8")), {
		other: "keep-fixture",
		new: "fixture",
	});
});

test("a slow catalog lookup cannot overwrite externally changed models or delay approval edits", async () => {
	const pipeline = new ModelPipeline();
	pipeline.rebuild = async () => {};
	let resume;
	const paused = new Promise((resolve) => {
		pipeline.catalog.lookup = () =>
			new Promise((done) => {
				resume = done;
				resolve();
			});
	});
	const saving = pipeline.upsertProvider({
		id: "delayed",
		api: "openai-completions",
		baseUrl: "http://localhost:9",
		models: [{ id: "demo" }],
		catalogId: "demo",
	});
	await paused;
	const external = '{"providers":{},"editedElsewhere":true}';
	try {
		await writeFile(join(dir, "models.json"), external);
		await pipeline.setPrefs({ approval: "ask" });
	} finally {
		resume({});
	}
	await assert.rejects(saving, /重试/);
	assert.equal(await readFile(join(dir, "models.json"), "utf8"), external);
});

test("a real Pi runtime sees the saved local endpoint and its removal after restart", async () => {
	const piDir = await mkdtemp(join(dir, "empty-pi-"));
	const pipeline = new ModelPipeline({ piDir });
	pipeline.catalog.lookup = async () => ({});
	await pipeline.init();
	await pipeline.upsertProvider({
		id: "local-fixture",
		baseUrl: "http://127.0.0.1:9/v1",
		api: "openai-completions",
		apiKey: "fixture-only",
		models: [{ id: "demo" }],
	});
	const restarted = new ModelPipeline({ piDir });
	await restarted.init();
	assert.equal(restarted.runtime.getModel("local-fixture", "demo")?.id, "demo");
	await restarted.removeProvider("local-fixture");
	assert.equal(restarted.runtime.getModel("local-fixture", "demo"), undefined);
});

test("rollback retains an intervening external edit and removes a newly created credentials file", async () => {
	const { editProviderFiles } = await import("./provider-files.mjs");
	const paths = { models: join(dir, "models.json"), keys: join(dir, "keys.json") };
	const external = '{"providers":{},"fromSync":true}';
	await assert.rejects(
		editProviderFiles(
			paths,
			({ models, keys }) => {
				models.providers.fixture = {};
				keys.fixture = "temporary-fixture";
			},
			async () => {
				await writeFile(paths.models, external);
				throw new Error("fixture publication failure");
			},
		),
		(e) => e instanceof AggregateError && e.errors[0].message === "fixture publication failure",
	);
	assert.equal(await readFile(paths.models, "utf8"), external);
	await assert.rejects(readFile(paths.keys), { code: "ENOENT" });
});

test("provider descriptions reveal at most the suffix of a long key and no short credential", async () => {
	const piDir = await mkdtemp(join(dir, "empty-pi-"));
	const pipeline = new ModelPipeline({ piDir });
	const ids = ["long", "short", "custom", "unset"];
	pipeline.runtime = {
		getAvailable: async () => [],
		getProviders: () => ids.map((id) => ({ id })),
		getProviderAuthStatus: () => ({}),
		getModels: () => [],
		getError: () => null,
	};
	await writeFile(join(dir, "keys.json"), '{"long":"fixture-prefix-4321","short":"xy"}');
	await writeFile(join(dir, "models.json"), '{"providers":{"custom":{"apiKey":"fixture-custom-9876"}}}');
	const { providers } = await pipeline.describe();
	assert.deepEqual(Object.fromEntries(providers.map((p) => [p.id, p.key_hint])), {
		long: "…4321",
		short: "…",
		custom: "…9876",
		unset: "",
	});
});

test("a saved custom provider retains special models and distinguishes unknown prices from free", async () => {
	const piDir = await mkdtemp(join(dir, "empty-pi-"));
	const p = new ModelPipeline({ piDir });
	p.catalog.lookup = async () => ({});
	await p.init();
	const endpoint = {
		id: "custom-probe",
		api: "openai-completions",
		baseUrl: "http://127.0.0.1:9/v1",
		apiKey: "fixture",
	};
	await p.upsertProvider({
		...endpoint,
		models: [
			{ id: "a-mini" },
			{ id: "b-mini", cost_in: 0 },
			{ id: "c-mini", cost_in: 0, cost_out: 0 },
			{ id: "deep-research" },
		],
	});
	await p.setPrefs({ provider: "custom-probe", model: "deep-research" });
	const description = await p.describe();
	const provider = description.providers.find((row) => row.id === endpoint.id);
	assert.equal(provider.test_model, "c-mini");
	assert.equal(description.selected.model, "deep-research");
	assert.equal(provider.models.find((m) => m.id === "a-mini").cost_in, null);
	assert.equal(provider.models.find((m) => m.id === "b-mini").cost_out, null);
	assert.equal(provider.models.find((m) => m.id === "c-mini").cost_in, 0);
	let tested;
	p.runtime.completeSimple = async (m) => {
		tested = m.id;
		return { content: [] };
	};
	await p.test(endpoint.id);
	assert.equal(tested, provider.test_model);
	await p.upsertProvider({ ...endpoint, models: [{ id: "solo" }] });
	assert.equal((await p.describe()).providers.find((row) => row.id === endpoint.id).test_model, "solo");
});

test("a dormant paid key survives account loss and restart until explicitly selected", async () => {
	const p = new ModelPipeline();
	await p.init();
	await p.setKey("openai", "synthetic-key");
	await assert.rejects(p.chooseOpenAI("oauth"), { status: 401 });
	assert.equal(p.openaiMethod, "api_key");
	await assert.rejects(p.chooseOpenAI("invalid"), { status: 400 });
	await p.chooseOpenAI("oauth", account());
	await p.runtime.logout("openai");
	await assert.rejects(p.runtime.getAuth("openai"), { status: 401 });
	await p.chooseOpenAI("signed_out");
	const again = new ModelPipeline();
	await again.init();
	assert.equal(again.openaiMethod, "signed_out");
	assert.equal(
		(await again.runtime.getAvailable()).some((m) => m.provider === "openai"),
		false,
	);
	await again.chooseOpenAI("api_key");
	assert.equal((await again.runtime.getAuth("openai")).auth.apiKey, "synthetic-key");
	assert.equal(again.runtime.isUsingOAuth("openai"), false);
});

const account = () => ({
	type: "oauth",
	access: "test-access",
	refresh: "test-refresh",
	expires: Date.now() + 3600000,
	accountId: "fixture",
});
test("a real cold SDK discovers a legacy subscription before applying saved keys", async () => {
	const auth = join(dir, "auth.json");
	await writeFile(auth, JSON.stringify({ openai: account() }));
	await writeFile(join(dir, "keys.json"), JSON.stringify({ openai: "synthetic-paid" }));
	const p = new ModelPipeline();
	await p.init();
	assert.equal(p.openaiMethod, "oauth");
	assert.equal(p.runtime.isUsingOAuth("openai"), true);
	assert.ok((await p.runtime.getAvailable()).some((m) => m.provider === "openai"));
	assert.equal((await p.runtime.getAuth("openai")).source, "OAuth");
	for (const disconnect of [() => p.setKey("openai", ""), () => p.chooseOpenAI("signed_out")]) {
		await disconnect();
		assert.equal(p.openaiMethod, "signed_out");
		assert.equal(JSON.parse(await readFile(auth, "utf8")).openai, undefined);
		await assert.rejects(p.chooseOpenAI("oauth"), { status: 401 });
		await p.chooseOpenAI("oauth", account());
	}
});
test("damaged provider choice diagnoses locally without activating a saved paid key", async () => {
	const path = join(dir, "provider-access.json");
	await writeFile(path, "{");
	await writeFile(join(dir, "keys.json"), JSON.stringify({ openai: "synthetic-paid" }));
	const p = new ModelPipeline();
	await p.init();
	assert.equal(p.openaiMethod, "signed_out");
	assert.match((await p.describe()).error, /provider-access.json/);
	await assert.rejects(p.runtime.getAuth("openai"), { status: 401 });
	assert.equal(await readFile(path, "utf8"), "{");
});

test("discovery and endpoint edits never take a saved credential to a different origin", async (t) => {
	const p = new ModelPipeline();
	p.rebuild = async () => {};
	p.catalog.lookup = async () => ({});
	const provider = {
		id: "sample",
		api: "openai-completions",
		baseUrl: "https://first.invalid/v1",
		models: [{ id: "sample" }],
	};
	await p.upsertProvider({ ...provider, apiKey: "sample-secret", headers: { "X-Model": "private" } });
	const before = await readFile(join(dir, "models.json"));
	const fetch = t.mock.method(globalThis, "fetch", async () => Response.json([]));
	const baseUrl = "https://second.invalid/v1";
	await assert.rejects(p.discover({ provider: provider.id, baseUrl }), { status: 400 });
	assert.equal(fetch.mock.callCount(), 0);
	await assert.rejects(p.upsertProvider({ ...provider, baseUrl }), { status: 400 });
	assert.deepEqual(await readFile(join(dir, "models.json")), before);
	await p.discover({ provider: provider.id, baseUrl: "https://first.invalid/v2" });
	assert.equal(fetch.mock.calls[0].arguments[1].headers.Authorization, "Bearer sample-secret");
	assert.equal(fetch.mock.calls[0].arguments[1].redirect, "error");
});

test("discovery cannot reveal an upstream diagnostic or send dormant account keys", async (t) => {
	const p = new ModelPipeline();
	p.openaiMethod = "signed_out";
	await writeFile(join(dir, "keys.json"), JSON.stringify({ openai: "sample-secret" }));
	const fetch = t.mock.method(globalThis, "fetch", async () => new Response("private-marker", { status: 401 }));
	await assert.rejects(
		p.discover({ provider: "openai", baseUrl: "https://catalog.invalid/v1" }),
		(error) => error.message.includes("401") && !error.message.includes("private-marker"),
	);
	assert.equal(fetch.mock.calls[0].arguments[1].headers.Authorization, undefined);
});

test("malformed saved keys cannot silently fall back to an older model credential", async (t) => {
	const p = new ModelPipeline();
	await writeFile(join(dir, "keys.json"), '{"private-marker":');
	await writeFile(
		join(dir, "models.json"),
		JSON.stringify({
			providers: { sample: { apiKey: "old", baseUrl: "https://catalog.invalid" } },
		}),
	);
	const fetch = t.mock.method(globalThis, "fetch", async () => Response.json([]));
	await assert.rejects(p.discover({ provider: "sample" }), /keys\.json/);
	assert.equal(fetch.mock.callCount(), 0);
});

test("provider descriptions cannot echo credentials embedded in a base URL", async () => {
	const p = new ModelPipeline();
	p.runtime = {
		getAvailable: async () => [],
		getProviders: () => [{ id: "demo" }],
		getProviderAuthStatus: () => ({}),
		getModels: () => [],
		getError: () => null,
	};
	const baseUrl = "https://catalog.invalid/v1?key=private-marker";
	await writeFile(join(dir, "models.json"), JSON.stringify({ providers: { demo: { baseUrl } } }));
	assert.doesNotMatch(JSON.stringify(await p.describe()), /private-marker/);
	await assert.rejects(p.upsertProvider({ id: "demo", baseUrl, api: "openai-completions", models: [{ id: "a" }] }), {
		status: 400,
	});
});

test("a damaged credential index keeps the host readable and disables model dispatch", async () => {
	await writeFile(join(dir, "keys.json"), '{"private-marker":');
	const p = new ModelPipeline({ piDir: join(dir, "pi") });
	await p.init();
	const description = await p.describe();
	assert.match(description.error, /keys\.json/);
	assert.doesNotMatch(JSON.stringify(description), /private-marker/);
	assert.equal(await p.currentModel(), undefined);
	await assert.rejects(p.test("demo"), /keys\.json/);
});

test("malformed provider metadata cannot crash host startup or activate fallback models", async () => {
	await writeFile(join(dir, "models.json"), '{"providers":{"private-marker":');
	const p = new ModelPipeline({ piDir: join(dir, "pi") });
	await p.init();
	const description = await p.describe();
	assert.match(description.error, /models\.json/);
	assert.doesNotMatch(JSON.stringify(description), /private-marker/);
	assert.equal(await p.currentModel(), undefined);
	await assert.rejects(p.test("sample"), /models\.json/);
});

test("model discovery rejects unsafe bases before contacting any server", async (t) => {
	const p = new ModelPipeline();
	const fetch = t.mock.method(globalThis, "fetch", async () => Response.json([]));
	for (const baseUrl of [
		"file:///tmp/catalog",
		"gopher://127.0.0.1",
		"http://user:pass@local",
		"http://local/?q=1",
		"https://local/#private",
		"https://local:0",
		"http://local:/v1",
		"http://local:65536",
		"http://local/a/../b",
		"http://local/a/%2E./b",
		"http://local/a\\b",
		"https://local/a%5Cb",
		"https://local/%00",
		"https://local/a%2F../b",
		"https://local/\nadmin",
		"http://local/%zz",
	]) {
		await assert.rejects(p.discover({ baseUrl }), { status: 400 }, baseUrl);
	}
	assert.equal(fetch.mock.callCount(), 0);
});

test("model discovery builds the requested local, LAN and remote models routes", async (t) => {
	const p = new ModelPipeline();
	const fetch = t.mock.method(globalThis, "fetch", async () => Response.json([]));
	await writeFile(
		join(dir, "models.json"),
		JSON.stringify({ providers: { local: { baseUrl: "http://127.0.0.1:11434/v1" } } }),
	);
	await p.discover({ provider: "local", baseUrl: "http://127.0.0.1:11434/v1///" });
	await p.discover({ provider: "local" });
	await p.discover({ baseUrl: "http://[::1]:11434/v1" });
	await p.discover({ baseUrl: "http://10.1.2.3:10808/model/", api: "anthropic-messages" });
	await p.discover({ baseUrl: "https://model.invalid/v1/", api: "anthropic-messages" });
	await p.discover({ baseUrl: "https://model.invalid/v1beta", api: "google-generative-ai", apiKey: "a+b&c" });
	assert.deepEqual(
		fetch.mock.calls.map((call) => String(call.arguments[0])),
		[
			"http://127.0.0.1:11434/v1/models",
			"http://127.0.0.1:11434/v1/models",
			"http://[::1]:11434/v1/models",
			"http://10.1.2.3:10808/model/v1/models",
			"https://model.invalid/v1/models",
			"https://model.invalid/v1beta/models?key=a%2Bb%26c",
		],
	);
	assert.equal(fetch.mock.calls.at(-1).arguments[1].headers.Authorization, undefined);
});

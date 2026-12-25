import test, { after } from "node:test";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import assert from "node:assert/strict";
const dir = await mkdtemp(join(tmpdir(), "coursive-device-choice-"));
process.env.AGENT_DATA_DIR = dir;
after(() => rm(dir, { recursive: true, force: true }));
const { ModelPipeline } = await import("./models.mjs");

test("explicit selection never sends a prompt to the first available provider", async () => {
	const pipeline = new ModelPipeline();
	const deepseek = { provider: "deepseek", id: "chat" };
	const openai = { provider: "openai", id: "gpt" };
	let available = [deepseek, openai];
	pipeline.runtime = { getAvailable: async () => available };
	assert.equal(await pipeline.currentModel(), deepseek);
	pipeline.prefs = { provider: "openai", model: "gpt" };
	assert.equal(await pipeline.currentModel(), openai);
	available = [deepseek];
	assert.equal(await pipeline.currentModel(), undefined);
});

test("the automatic text probe ranks available lightweight models by known price across registry changes", async () => {
	const pipeline = new ModelPipeline();
	for (const [provider, version] of [["google", "2"], ["compatible", "19"]]) {
		const model = (id, cost, name) => ({ provider, id, cost, name });
		const chosen = model("chat-" + version + "-lite", { input: 0.1, output: 0.2 });
		const rows = [
			model("deep-research-max-preview-" + version), model("image-mini"), model("veo-5"),
			model("embed-lite"), model("tts-flash"), model("mini-video"), model("audio-chat"),
			model("special", undefined, "Deep Research"), model("chat", { input: 0, output: 0 }),
			model("a-flash-unknown"), model("a-mini-partial", { input: 0 }), chosen,
			model("chat-nano", { input: 0, output: 5 }), { ...model("free-mini"), available: false },
		];
		let calls = 0;
		pipeline.runtime = {
			getAvailable: async () => rows,
			completeSimple: async (m, _context, options) => {
				calls++;
				assert.equal(m, chosen);
				assert.equal(options.maxRetries, 0);
				return { content: [{ type: "text", text: "ok" }] };
			},
		};
		for (const reverse of [false, true]) {
			if (reverse) rows.reverse();
			assert.equal(await pipeline.currentModel(), chosen);
			assert.equal((await pipeline.test(provider)).model, provider + "/" + chosen.id);
		}
		assert.equal(calls, 2);
	}
});

test("an explicit missing model or an all-special list makes zero upstream requests", async () => {
	const pipeline = new ModelPipeline();
	const special = { provider: "fixture", id: "image-generation" };
	pipeline.runtime = {
		getModel: () => undefined, getAvailable: async () => [special],
		completeSimple: () => assert.fail("unexpected probe"),
	};
	for (const id of ["removed", null, ""]) {
		await assert.rejects(pipeline.test("fixture", id), { status: 404 });
	}
	assert.equal(await pipeline.currentModel(), undefined);
	await assert.rejects(pipeline.test("fixture"), /自行选择/);
	pipeline.prefs = { provider: "fixture", model: special.id };
	assert.equal(await pipeline.currentModel(), special);
});

test("probe errors preserve actionable HTTP status and make only one call", async () => {
	const pipeline = new ModelPipeline();
	const m = { provider: "fixture", id: "solo" };
	for (const code of [401, 403, 404, 429]) {
		let calls = 0;
		pipeline.runtime = {
			getModel: () => m,
			completeSimple: async () => {
				calls++;
				if (code === 403) throw Object.assign(new Error("fixture"), { status: code });
				return { stopReason: "error", errorMessage: "provider status " + code };
			},
		};
		await assert.rejects(pipeline.test(m.provider, m.id), { status: code });
		assert.equal(calls, 1);
	}
});

test("legacy model choices migrate locally and ignore a peer across restarts and preference edits", async () => {
	const shared = join(dir, "assistant.json");
	const selected = { provider: "tablet", model: "chat", vision: "tablet/visual" };
	await writeFile(shared, JSON.stringify({ ...selected, persona: "before" }));
	const chat = { provider: "tablet", id: "chat" };
	const visual = { provider: "tablet", id: "visual", input: ["image"] };
	const start = async () => {
		const p = new ModelPipeline({ piDir: dir });
		p.rebuild = async () => { p.runtime = { getAvailable: async () => [chat, visual] }; };
		await p.init();
		return p;
	};
	await start();
	assert.deepEqual(JSON.parse(await readFile(shared)), { persona: "before" });
	const peer = { provider: "antigravity-cli", model: "mac", vision: "mac/vision" };
	const portable = { persona: "tutor", autoTitle: false, approval: "ask", thinking: "low" };
	await writeFile(shared, JSON.stringify({ ...portable, ...peer }));
	const p = await start();
	assert.equal(await p.currentModel(), chat);
	assert.equal(await p.visionModel(), visual);
	assert.deepEqual(p.prefs, { ...selected, ...portable, plainReplies: false });
	await p.setPrefs({ provider: "tablet", model: "explicit-offline", vision: "" });
	assert.deepEqual(JSON.parse(await readFile(shared)), portable);
	assert.equal(await (await start()).currentModel(), undefined);
});

test("a failed portable edit retains the migrated device choice for the next sync", async () => {
	const selected = { provider: "windows", model: "local", vision: "" };
	const shared = join(dir, "assistant.json");
	await rm(join(dir, "model-choice.json"), { force: true });
	await writeFile(shared, JSON.stringify({ ...selected, approval: "invalid" }));
	const p = new ModelPipeline();
	await assert.rejects(p.setPrefs({ persona: "new" }), /审批模式/);
	assert.deepEqual(JSON.parse(await readFile(join(dir, "model-choice.json"))), { version: 1, ...selected });
	await writeFile(shared, JSON.stringify({ provider: "antigravity-cli", model: "mac", approval: "ask" }));
	await p.setPrefs({ persona: "ok" });
	assert.equal(p.prefs.provider, "windows");
	assert.equal(p.prefs.model, "local");
	assert.equal(p.prefs.approval, "ask");
});

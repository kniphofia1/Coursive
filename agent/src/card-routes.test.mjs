import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { Bot } from "./bot.mjs";

// Another device of the learner answers a card through the daemon
// (docs/specs/0060-device-links.md).
async function startHost(t, cards) {
	const dir = await mkdtemp(join(tmpdir(), "coursive-cards-"));
	await writeFile(join(dir, "models-dev.json"), JSON.stringify({ fixture: { id: "fixture", models: {} } }));
	await mkdir(join(dir, "bot"), { recursive: true });
	await writeFile(join(dir, "bot", "proposals.json"), JSON.stringify(cards));
	const child = spawn(process.execPath, [new URL("./host.mjs", import.meta.url).pathname], {
		env: {
			...process.env,
			HOME: dir,
			USERPROFILE: dir,
			AGENT_DATA_DIR: dir,
			LIBRARY_ROOT: dir,
			AGENT_DISABLE_AGY_CLI: "1",
			PI_OFFLINE: "1",
			COURSIVE_TOKEN: "cards",
		},
		stdio: ["ignore", "pipe", "ignore"],
	});
	const exited = new Promise((resolve) => child.once("close", resolve));
	t.after(async () => {
		child.kill();
		await exited;
		await rm(dir, { recursive: true, force: true });
	});
	const port = await new Promise((resolve, reject) => {
		let out = "";
		child.stdout.on("data", (chunk) => {
			out += chunk;
			const ready = /AGENT_READY (\d+)/.exec(out);
			if (ready) resolve(Number(ready[1]));
		});
		child.once("exit", (code) => reject(new Error(`host exited with ${code}`)));
	});
	const call = async (method, path, body) => {
		const res = await fetch(`http://127.0.0.1:${port}${path}`, {
			method,
			headers: { authorization: "Bearer cards", "content-type": "application/json" },
			body: body && JSON.stringify(body),
		});
		return [res.status, await res.json()];
	};
	return { call, stored: async () => JSON.parse(await readFile(join(dir, "bot", "proposals.json"), "utf8")) };
}

const card = (id, over = {}) => ({
	id,
	kind: "settings",
	title: `Card ${id}`,
	lines: ["One"],
	op: { type: "jobs", action: "pause", ids: ["j"] },
	state: "pending",
	created: Date.now() - 1000,
	...over,
});

test("another device answers exactly the waiting card it saw", async (t) => {
	const { call, stored } = await startHost(t, [
		card("old", { created: Date.now() - 2 * 86_400_000 }),
		card("done", { state: "applied" }),
		card("app", { op: { type: "settings", app: {} } }),
		card("a"),
	]);
	const [, waiting] = await call("GET", "/proposals");
	assert.deepEqual(
		waiting.map((c) => [c.id, c.local]),
		[
			["a", false],
			["app", true],
		],
	);
	const [a, app] = waiting;
	assert.equal("op" in a, false);

	assert.equal((await call("POST", "/proposals/a/answer", { accept: false }))[0], 400);
	assert.equal((await call("POST", "/proposals/a/answer", { accept: false, digest: app.digest }))[0], 409);
	assert.equal((await stored()).find((c) => c.id === "a").state, "pending");
	const [status, answered] = await call("POST", "/proposals/a/answer", { accept: false, digest: a.digest });
	assert.deepEqual([status, answered.state], [200, "dismissed"]);
	assert.equal((await call("POST", "/proposals/a/answer", { accept: true, digest: a.digest }))[0], 409);

	// The app of this device applies its own settings, so only declining works from elsewhere.
	assert.equal((await call("POST", "/proposals/app/answer", { accept: true, digest: app.digest }))[0], 409);
	assert.equal((await call("POST", "/proposals/app/answer", { accept: false, digest: app.digest }))[0], 200);
	assert.deepEqual((await call("GET", "/proposals"))[1], []);
});

test("a card reports when it was added and answered", async (t) => {
	const dir = await mkdtemp(join(tmpdir(), "coursive-cards-"));
	t.after(() => rm(dir, { recursive: true, force: true }));
	const bot = new Bot(dir);
	await bot.load();
	const seen = [];
	bot.cardChanged = (p) => seen.push(p.state);
	const p = await bot.propose({ kind: "jobs", title: "t", op: { type: "jobs" } });
	await bot.transition(p.id, ["pending"], "dismissed", null, (s) => s, bot.waiting()[0].digest);
	assert.deepEqual(seen, ["pending", "dismissed"]);
});

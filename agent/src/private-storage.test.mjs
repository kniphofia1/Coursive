import assert from "node:assert/strict";
import fs from "node:fs/promises";
import { syncBuiltinESMExports } from "node:module";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { Bot } from "./bot.mjs";
import { MemoryStore } from "./memory.mjs";
import { TaskScheduler } from "./tasks.mjs";

async function fixture(t) {
	const dir = await fs.mkdtemp(join(tmpdir(), "coursive-private-"));
	t.after(async () => {
		t.mock.restoreAll();
		syncBuiltinESMExports();
		await fs.rm(dir, { recursive: true, force: true });
	});
	return dir;
}

function deny(t, method, path) {
	const original = fs[method];
	t.mock.method(fs, method, async (p, ...args) => {
		if (p === path) throw Object.assign(Error("denied"), { code: "EACCES" });
		return original(p, ...args);
	});
	syncBuiltinESMExports();
}

test("an incomplete memory index cannot authorize a write past the quota", async t => {
	const dir = await fixture(t);
	const memory = new MemoryStore(dir);
	await memory.init();
	await memory.write("notes/first.md", "first entry");
	deny(t, "readdir", join(dir, "notes"));
	await assert.rejects(memory.write("profile.md", "new profile"), { code: "EACCES" });
	await assert.rejects(fs.stat(join(dir, "profile.md")), { code: "ENOENT" });
});

for (const key of ["bot", "memory", "tasks.json", "tasks-runs.jsonl"]) {
	test("a privacy mode failure is visible for " + key, { skip: process.platform === "win32" }, async t => {
		const dir = await fixture(t);
		const path = join(dir, key);
		if (key.includes(".")) await fs.writeFile(path, key.endsWith("json") ? '{"tasks":[]}' : "");
		else await fs.mkdir(path);
		await fs.chmod(path, key.includes(".") ? 0o644 : 0o755);
		deny(t, "chmod", path);
		const setup = key === "bot" ? new Bot(dir).load()
			: key === "memory" ? new MemoryStore(path).init()
			: new TaskScheduler(dir).load();
		await assert.rejects(setup, { code: "EACCES" });
	});
}

test("a temporarily obstructed task file never receives regular-file permissions", { skip: process.platform === "win32" }, async t => {
	const dir = await fixture(t);
	const task = new TaskScheduler(dir);
	await fs.mkdir(task.file, { mode: 0o700 });
	await task.load();
	assert.equal((await fs.stat(task.file)).mode & 0o777, 0o700);
});

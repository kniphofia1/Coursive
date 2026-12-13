import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtemp, readFile, readdir, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

test("init refuses overwrite, validates entries, exercises selection and packs", async t => {
	const root = await mkdtemp(join(tmpdir(), "plugin-cli-"));
	t.after(() => rm(root, {recursive: true, force: true}));
	const run = (...args) => spawnSync(process.execPath, [fileURLToPath(new URL("./plugin.mjs", import.meta.url)), ...args], {cwd: root, encoding: "utf8"});
	const id = "new-plugin";
	assert.notEqual(run("init", "../invalid").status, 0);
	for (const args of [["init", id], ["validate", id, "--host", "3.1.0"], ["sim", id], ["pack", id, "--out", "dist"]]) {
		const r = run(...args);
		assert.equal(r.status, 0, r.stdout + r.stderr);
		if (args[0] === "sim") assert.match(r.stdout, /selection quote only/);
	}
	assert.notEqual(run("init", id).status, 0);
	assert.equal(JSON.parse(await readFile(join(root, id, "package.json"))).coursive.id, id);
	assert.deepEqual(await readdir(join(root, "dist")), ["coursive-plugin-new-plugin-0.1.0.tgz"]);
});

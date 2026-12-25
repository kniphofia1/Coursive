import assert from "node:assert/strict";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { Catalog } from "./catalog.mjs";

test("invalid catalog refreshes preserve the last readable offline snapshot", async t => {
	const dir = await mkdtemp(join(tmpdir(), "offline-catalog-"));
	t.after(() => rm(dir, { recursive: true, force: true }));
	const catalog = new Catalog(dir);
	const valid = { local: { id: "local", name: "Local", models: { test: { id: "test" } } } };
	const bytes = JSON.stringify(valid);
	await writeFile(catalog.file, bytes);
	let next;
	t.mock.method(globalThis, "fetch", async () => Response.json(next));
	for (next of [[], null, { local: { id: "local", models: { broken: null } } }]) {
		assert.deepEqual(await catalog.load({ refresh: true }), valid);
		assert.equal(await readFile(catalog.file, "utf8"), bytes);
	}
	next = { sample: { id: "sample", name: "Demo", models: {} } };
	assert.deepEqual(await catalog.load({ refresh: true }), next);
	assert.deepEqual(await new Catalog(dir).load(), next);
});

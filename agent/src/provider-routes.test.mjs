import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";

// A blank compatible endpoint used to post to /providers/, which matched no
// route and came back as a bare "not found". The id must reach validation.
async function startHost(t, setupCatalog) {
	const dir = await mkdtemp(join(tmpdir(), "coursive-provider-"));
	const token = "provider-route-test";
	await writeFile(join(dir, "models-dev.json"), JSON.stringify({ fixture: { id: "fixture", models: {} } }));
	const args = [];
	if (setupCatalog) {
		await writeFile(join(dir, "keys.json"), JSON.stringify({ openai: "fixture" }));
		await writeFile(
			join(dir, "models-store.json"),
			JSON.stringify({
				openai: { models: [], checkedAt: Date.now(), lastModified: 1 },
			}),
		);
		args.push("--import", "data:text/javascript," + encodeURIComponent(`(${setupCatalog})();`));
	}
	const child = spawn(process.execPath, [...args, new URL("./host.mjs", import.meta.url).pathname], {
		env: {
			...process.env,
			PI_OFFLINE: setupCatalog ? undefined : "1",
			HOME: dir,
			USERPROFILE: dir,
			AGENT_DATA_DIR: dir,
			LIBRARY_ROOT: dir,
			AGENT_DISABLE_AGY_CLI: "1",
			COURSIVE_TOKEN: token,
		},
		stdio: ["ignore", "pipe", "pipe"],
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
	const call = (method, path, body) =>
		fetch(`http://127.0.0.1:${port}${path}`, {
			method,
			headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
			body: body === undefined ? undefined : JSON.stringify(body),
		});
	return { call, dir };
}

test("manual catalog sync bypasses Pi throttling and still returns models.dev during a Pi outage", async (t) => {
	const { call, dir } = await startHost(t, () => {
		let syncs = 0;
		let requests = 0;
		globalThis.fetch = async (input) => {
			const url = new URL(input);
			if (url.hostname === "models.dev") {
				return Response.json({
					openai: { id: "openai", name: `Directory ${++syncs}`, npm: "@ai-sdk/openai", models: {} },
				});
			}
			if (url.hostname === "pi.dev" && url.pathname === "/api/models/providers/openai") {
				const response =
					++requests === 1
						? Response.json([{ id: "gpt-6.4-test", baseUrl: "https://api.openai.com/v1" }], {
								headers: { "last-modified": "Fri, 01 Jan 2100 00:00:00 GMT" },
							})
						: new Response(null, { status: 503 });
				const { writeFile } = await import("node:fs/promises");
				await writeFile(process.env.AGENT_DATA_DIR + "/pi-status", String(response.status));
				return response;
			}
			return new Response(null, { status: 503 });
		};
	});
	const get = async (path) => {
		const response = await call("GET", path);
		assert.equal(response.status, 200);
		return (await response.json()).providers;
	};
	const hasNewModel = async () =>
		(await get("/models")).find((p) => p.id === "openai").models.some((m) => m.id === "gpt-6.4-test");
	await get("/catalog/providers");
	assert.equal(await hasNewModel(), false);
	for (const [name, piStatus] of [
		["Directory 1", "200"],
		["Directory 2", "503"],
	]) {
		assert.equal((await get("/catalog/providers?refresh=1"))[0].name, name);
		assert.equal(await readFile(join(dir, "pi-status"), "utf8"), piStatus);
		assert.equal(await hasNewModel(), true);
	}
});

test("manual sync still reports a models.dev failure when there is no directory cache", async (t) => {
	const { call, dir } = await startHost(t, () => {
		globalThis.fetch = async () => new Response(null, { status: 503 });
	});
	await rm(join(dir, "models-dev.json"));
	const response = await call("GET", "/catalog/providers?refresh=1");
	assert.equal(response.status, 500);
	assert.match((await response.json()).error, /models\.dev/);
});

test("an empty provider id reports the rule instead of not found", async (t) => {
	const { call } = await startHost(t);
	const res = await call("PUT", "/providers/", {});
	assert.equal(res.status, 400);
	assert.match((await res.json()).error, /ID/);
});

test("a provider id with a slash is refused by the same rule", async (t) => {
	const { call } = await startHost(t);
	const res = await call("PUT", "/providers/bad%2Fid", {
		base_url: "https://example.test/v1",
		api: "openai-completions",
		api_key: "k",
		models: [{ id: "m" }],
	});
	assert.equal(res.status, 400);
	assert.match((await res.json()).error, /ID/);
});

test("a named provider still saves", async (t) => {
	const { call, dir } = await startHost(t);
	const res = await call("PUT", "/providers/demo", {
		base_url: "https://example.test/v1",
		api: "openai-completions",
		api_key: "k",
		models: [{ id: "demo-model" }],
	});
	assert.equal(res.status, 200);
	const body = await res.json();
	assert.ok(body.providers.some((p) => p.id === "demo" && p.custom === true));
	const saved = JSON.parse(await readFile(join(dir, "models.json"), "utf8"));
	assert.equal(saved.providers.demo.baseUrl, "https://example.test/v1");
});

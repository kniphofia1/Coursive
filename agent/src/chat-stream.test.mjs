import assert from "node:assert/strict";
import { EventEmitter, once } from "node:events";
import { createServer, request } from "node:http";
import test from "node:test";
import { chatRoute } from "./chat-stream.mjs";
import { readJson } from "./http.mjs";

function fixture() {
	const model = { id: "local", provider: "fixture" };
	const watch = new Set();
	const session = {
		sessionId: "demo", model, sessionManager: {
			getEntries: () => [], getBranch: () => [], getLeafId: () => null,
		},
		subscribe(listener) {
			watch.add(listener);
			return () => watch.delete(listener);
		},
	};
	const conv = { kind: "chat", session };
	const saves = [];
	const deps = {
		body: readJson, sessions: { save: async manager => saves.push(manager) },
		openConversation: async () => conv, pipeline: { currentModel: async () => model, prefs: {} },
		bot: { state: { memory: {} } }, refreshPrompt: async () => {},
	};
	return { conv, deps, session, saves, watch };
}

test("disconnect during preparation never starts a model and releases the conversation", async () => {
	const { conv, deps, session } = fixture();
	const response = new EventEmitter();
	deps.body = async () => ({ message: "demo" });
	deps.pipeline.currentModel = async () => {
		response.emit("close");
		return session.model;
	};
	let prompted = false;
	session.prompt = async () => { prompted = true; };
	await assert.rejects(chatRoute(deps)({}, [], response), { name: "AbortError" });
	assert.equal(prompted, false);
	assert.equal(conv.busy, false);
	assert.equal(response.listenerCount("close"), 0);
});

test("dropping an SSE client aborts the active prompt and settles its checkpoint", { timeout: 10000 }, async t => {
	const { conv, deps, session, saves, watch } = fixture();
	const active = Promise.withResolvers();
	const finished = Promise.withResolvers();
	const upstream = new AbortController();
	session.prompt = async () => {
		for (const listener of watch) listener({
			type: "message_update", assistantMessageEvent: { type: "text_delta", delta: "hello" },
		});
		return active.promise;
	};
	session.abort = async () => {
		upstream.abort();
		active.reject(upstream.signal.reason);
	};
	const handler = chatRoute(deps);
	const server = createServer((req, res) => handler(req, [], res).then(finished.resolve, finished.reject));
	server.listen(0, "127.0.0.1");
	await once(server, "listening");
	t.after(() => {
		server.closeAllConnections();
		server.close();
	});
	const client = request({ host: "127.0.0.1", port: server.address().port, method: "POST", path: "/chat" });
	const response = once(client, "response");
	client.end(JSON.stringify({ message: "demo" }));
	const [res] = await response;
	let data = "";
	for await (const chunk of res) {
		data += chunk;
		if (data.includes('"delta":"hello"')) break;
	}
	assert.match(data, /"type":"start"/);
	assert.match(data, /"delta":"hello"/);
	await finished.promise;
	assert.ok(upstream.signal.aborted);
	assert.deepEqual(saves, [session.sessionManager]);
	assert.deepEqual(conv.fileParts, []);
	assert.equal(conv.busy, false);
	assert.equal(watch.size, 0);
});

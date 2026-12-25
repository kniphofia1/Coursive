import test from "node:test";
import assert from "node:assert/strict";
import { bindAccess } from "./provider-access.mjs";

function fixture(method, source) {
	const model = {provider:"openai", id:"model"};
	const calls = [];
	const runtime = {
		isUsingOAuth: () => source !== "runtime",
		getAvailable: async () => [model, {provider:"custom"}],
		getAuth: async provider => {
			calls.push(provider);
			if (provider !== model) return {source:"runtime"};
			if (source instanceof Error) throw source;
			return {source};
		},
	};
	bindAccess(runtime, method);
	return {model, runtime, calls};
}

test("account mode, sign out and explicit paid key have distinct dispatch boundaries", async () => {
	for (const [mode, source] of [["oauth","OAuth"],["api_key","runtime"]]) {
		const {model,runtime} = fixture(mode,source);
		assert.equal((await runtime.getAuth(model)).source,source);
		assert.equal((await runtime.getAuth("custom")).source,"runtime");
	}
	for (const mode of ["signed_out","oauth"]) {
		const {model,runtime,calls} = fixture(mode,"runtime");
		await assert.rejects(runtime.getAuth(model),{status:401});
		assert.equal(calls.length,0);
		assert.deepEqual(await runtime.getAvailable(),[{provider:"custom"}]);
	}
	const {model,runtime} = fixture("oauth","environment");
	await assert.rejects(runtime.getAuth(model),{status:401});
	await assert.rejects(runtime.getAuth(model,{apiKey:"synthetic"}),{status:401});
});

test("expired, rate limited and offline account requests never retry with a different credential", async () => {
	for (const status of [401,429,503]) {
		const {model,runtime,calls}=fixture("oauth",Object.assign(new Error("unavailable"),{status}));
		await assert.rejects(runtime.getAuth(model),{status});
		assert.deepEqual(calls,[model]);
	}
});

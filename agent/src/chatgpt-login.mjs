// A sign-in belongs to this installation. The SDK handles PKCE, loopback
// callback validation, credential storage and refresh. Only its URL reaches UI.
import { randomUUID } from "node:crypto";
import { readFile, writeFile } from "node:fs/promises";
import { join } from "node:path";

export function chatGPTLogin(pipeline, directory) {
	let active;
	let state = { status: "idle" };
	async function start() {
		if (active) return active;
		const controller = new AbortController();
		const timer = setTimeout(() => controller.abort(), 5 * 60_000);
		state = { status: "waiting" };
		let opened, rejected;
		let exchangeStarted = false;
		active = new Promise((resolve, reject) => { opened = resolve; rejected = reject; });
		const started = active;
		(async () => {
			const file = join(directory, "oauth-device-id");
			let id;
			try { id = (await readFile(file, "utf8")).trim(); }
			catch (error) {
				if (error.code !== "ENOENT") throw error;
				id = randomUUID();
				await writeFile(file, id, { mode: 0o600, flag: "wx" });
			}
			const runtime = await pipeline.loginRuntime();
			const account = await runtime.login("openai", "oauth", {
				signal: controller.signal,
				notify(event) {
					// The bundled SDK offers a manual paste after a bind failure.
					// The app only accepts the loopback callback.
					if (event.type === "info" && event.message?.startsWith("Could not listen on http://127.0.0.1:1455/")) {
						if (/\bEADDRINUSE\b/.test(event.message)) throw Object.assign(new Error("Callback port busy"), {code: "EADDRINUSE"});
						throw new Error("Callback listener unavailable");
					}
					if (event.type === "progress" && event.message?.startsWith("Exchanging")) exchangeStarted = true;
					if (event.type === "auth_url") {
						const url = new URL(event.url);
						if (url.origin !== "https://auth.openai.com") throw new Error("未知的登录地址");
						opened({ url: url.href });
					}
				},
				prompt({signal}) {
					return new Promise((_, reject) => {
						if (signal.aborted) reject(new Error("登录已结束"));
						else signal.addEventListener("abort", () => reject(new Error("登录已结束")), { once: true });
					});
				}
			}, { agentName: "Coursive", getDeviceId: () => id });
			const available = (await runtime.getAvailable()).filter((model) => model.provider === "openai");
			const model = available.find((model) => model.id === pipeline.prefs.model) ?? available[0];
			if (!model) throw new Error("登录后没有可用的 OpenAI 模型");
			await pipeline.setPrefs({ provider: model.provider, model: model.id });
			await pipeline.chooseOpenAI("oauth", account);
			state = { status: "done" };
			opened(state);
		})().catch((error) => {
			const portBusy = error?.code === "EADDRINUSE" || /port 1455 is in use/i.test(error?.message ?? "");
			state = portBusy
				? { status: "error", phase: "callback_busy", error: "本机登录端口 1455 正被占用，请结束其他登录后重试。" }
				: { status: "error", phase: exchangeStarted ? "token_exchange" : "authorization", error: "登录未完成，请确认网络可访问 OpenAI 后重试。" };
			rejected(new Error(state.error));
		}).finally(() => { clearTimeout(timer); active = null; });
		return started;
	}
	return { start, status: () => state };
}

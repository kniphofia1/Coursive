// Text inference through the learner’s locally authenticated Google CLI.
import { constants } from "node:fs";
import { access, open, stat } from "node:fs/promises";
import { homedir } from "node:os";
import { delimiter, isAbsolute, join } from "node:path";
import { runAgy, agySessionArgs, AgyLimitError } from "./agy-process.mjs";
import { createAssistantMessageEventStream } from "@earendil-works/pi-ai";
import { replaceFile } from "./atomic-file.mjs";

export const AGY_PROVIDER_ID = "antigravity-cli";
export const AGY_API = "antigravity-cli";
export const AGY_DISPLAY_NAME = "Antigravity CLI";
const CACHE_FILENAME = "agy-models.json";
const DISCOVER_TIMEOUT_MS = 15_000;
const RUN_TIMEOUT_MS = 5 * 60_000;

const ZERO_COST = Object.freeze({
	input: 0,
	output: 0,
	cacheRead: 0,
	cacheWrite: 0,
	total: 0,
});

export async function installedAgy({
	env = process.env,
	home = homedir(),
	platform = process.platform,
} = {}) {
	const windows = platform === "win32";
	const names = windows ? ["agy.exe"] : ["agy"];
	const pathDirs = (env.PATH ?? "").split(delimiter).filter(Boolean);
	const defaultDirs = windows
		? [env.LOCALAPPDATA && join(env.LOCALAPPDATA, "agy", "bin"), join(home, ".local", "bin")]
		: [join(home, ".local", "bin"), "/opt/homebrew/bin", "/usr/local/bin"];

	const candidates = [];
	if (env.AGY_PATH) candidates.push(env.AGY_PATH);
	for (const dir of [...new Set([...pathDirs, ...defaultDirs].filter(Boolean))]) {
		for (const name of names) candidates.push(join(dir, name));
	}
	for (const path of candidates) {
		if (!isAbsolute(path) || (windows && !/\.exe$/i.test(path))) continue;
		try {
			await access(path, windows ? constants.F_OK : constants.X_OK);
			if ((await stat(path)).isFile()) return path;
		} catch {
			// Check next candidate path.
		}
	}
	return null;
}

/** Parse `agy models` stdout (stripping ANSI codes & spinner carriage returns). */
export function parseAgyModels(stdout) {
	const text = String(stdout ?? "");
	const seen = new Set();
	const models = [];
	for (const rawLine of text.split("\n")) {
		const cleaned = (rawLine.split("\r").pop() ?? "").replace(/\x1b\[[0-9;?]*[A-Za-z]/g, "").trim();
		if (!cleaned) continue;
		const match = /^([a-z0-9][a-z0-9._-]{1,80})(?:\t+|\s{2,})(.+?)\s*$/i.exec(cleaned);
		if (!match) continue;
		const id = match[1];
		const name = match[2].trim();
		if (!validName(name) || seen.has(id) || models.length >= 256) continue;
		seen.add(id);
		models.push({
			id,
			name: name || id,
			api: AGY_API,
			reasoning: /high|xhigh|opus|pro|thinking/i.test(id),
			input: ["text"],
			contextWindow: 1_000_000,
			maxTokens: 65_536,
			cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
		});
	}
	return models;
}

const catalogTTL = 6 * 60 * 60_000;
const retryTTL = 60_000;
const refreshes = new Map();
const validName = (name) =>
	typeof name === "string" && name.length > 0 && name.length <= 160 && !/[\x00-\x1f\x7f]/.test(name);

function validModel(m) {
	return (
		m &&
		/^[a-z0-9][a-z0-9._-]{1,80}$/i.test(m.id) &&
		typeof m.id === "string" &&
		validName(m.name) &&
		m.api === AGY_API &&
		typeof m.reasoning === "boolean" &&
		Array.isArray(m.input) &&
		m.input.length === 1 &&
		m.input[0] === "text" &&
		m.contextWindow === 1_000_000 &&
		m.maxTokens === 65_536 &&
		m.cost &&
		["input", "output", "cacheRead", "cacheWrite"].every((key) => m.cost[key] === 0)
	);
}

async function readCachedModels(path) {
	if (!path) return null;
	let file;
	try {
		file = await open(path, "r");
		if ((await file.stat()).size > 512 * 1024) return null;
		const cache = JSON.parse(await file.readFile("utf8"));
		if (
			!Array.isArray(cache.models) ||
			cache.models.length > 256 ||
			!cache.models.every(validModel) ||
			!Number.isSafeInteger(cache.checkedAt)
		)
			return null;
		const age = Date.now() - cache.checkedAt;
		if (age < 0 || age >= (cache.models.length ? catalogTTL : retryTTL)) return null;
		// Only admit data produced by the model-list parser, including after a cache edit.
		return parseAgyModels(cache.models.map((m) => m.id + "\t" + m.name).join("\n"));
	} catch {
		return null;
	} finally {
		await file?.close();
	}
}

export async function discoverAgyModels(binary, { cachePath, env, timeoutMs = DISCOVER_TIMEOUT_MS } = {}) {
	let listing = "",
		models = [];
	try {
		await runAgy(binary, ["models"], {
			env,
			timeoutMs,
			onLine(line) {
				if (listing.length + line.length > 512 * 1024) throw new AgyLimitError();
				listing += line + "\n";
			},
		});
		models = parseAgyModels(listing);
	} catch {
		// Cache offline probes briefly so repeated model-list requests share the retry delay.
	}
	if (cachePath) {
		// The live listing is usable without its optional offline cache.
		await replaceFile(cachePath, JSON.stringify({ checkedAt: Date.now(), models }) + "\n", 0o600).catch(
			() => {},
		);
	}
	return models;
}

function extractTextParts(content) {
	if (typeof content === "string") return content;
	if (!Array.isArray(content)) return "";
	const chunks = [];
	let sawImage = false;
	for (const part of content) {
		if (!part || typeof part !== "object") continue;
		if (part.type === "text" && typeof part.text === "string" && part.text) {
			chunks.push(part.text);
		} else if (part.type === "image") {
			sawImage = true;
		} else if (part.type === "toolCall" && part.name) {
			chunks.push(`[工具调用 ${part.name}]`);
		}
	}
	if (sawImage) chunks.push("[附带图片：当前文本通道未传输原始像素，请基于已有文字内容作答]");
	return chunks.join("\n");
}

const escapeFrame = (value) => value.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;");

/** Serialize a Pi TranscriptContext into a single clean text prompt for `agy`. */
export function formatAgyPrompt(context) {
	const sections = [
		"You are answering directly as the built-in study assistant inside Coursive.",
		"Reply using ONLY the system instructions and conversation context provided below.",
		"Do NOT call any workspace, shell, browser, MCP, or filesystem tools; answer directly in clear Markdown matching the user's language.",
	];
	if (typeof context?.systemPrompt === "string" && context.systemPrompt.trim()) {
		sections.push(
			`<coursive_system_instructions>\n${escapeFrame(context.systemPrompt.trim())}\n</coursive_system_instructions>`,
		);
	}
	const messages = Array.isArray(context?.messages) ? context.messages : [];
	if (messages.length === 1 && messages[0]?.role === "user") {
		const text = extractTextParts(messages[0].content).trim();
		if (text) sections.push(`<user_request>\n${escapeFrame(text)}\n</user_request>`);
	} else if (messages.length > 0) {
		const transcript = [];
		for (const msg of messages) {
			const role =
				msg.role === "assistant"
					? "Assistant"
					: msg.role === "toolResult"
						? `Tool(${msg.toolName ?? "result"})`
						: "User";
			const body = extractTextParts(msg.content).trim();
			if (body) transcript.push(`${role}:\n${body}`);
		}
		if (transcript.length) {
			sections.push(`<conversation>\n${escapeFrame(transcript.join("\n\n"))}\n</conversation>`);
			sections.push("Respond to the latest User message directly.");
		}
	}
	return sections.join("\n\n");
}

function friendlyAgyError(raw) {
	const text = String(raw ?? "").trim();
	if (/auth|login|sign.?in|unauthenticated|credential/i.test(text)) {
		return "Antigravity CLI 尚未登录或授权已失效，请在终端运行 agy 完成 Google 账号登录后重试。";
	}
	if (/quota|rate.?limit|429|exhausted/i.test(text)) {
		return "当前 Google 订阅额度已达上限，请稍后再试或切换其他模型。";
	}
	return "Antigravity CLI 调用失败，请检查本机 CLI 状态后重试。";
}

function usageFromAgy(u) {
	const input = Number(u?.input_tokens ?? 0) || 0;
	const output = Number(u?.output_tokens ?? 0) || 0;
	const cacheRead = Number(u?.cache_read_tokens ?? 0) || 0;
	const totalTokens = Number(u?.total_tokens ?? input + output) || input + output;
	return {
		input,
		output,
		cacheRead,
		cacheWrite: 0,
		totalTokens,
		cost: { ...ZERO_COST },
	};
}

export function streamAntigravityCli(binary, model, context, options = {}) {
	const stream = createAssistantMessageEventStream();
	const partial = {
		role: "assistant",
		content: [],
		api: model.api ?? AGY_API,
		provider: model.provider ?? AGY_PROVIDER_ID,
		model: model.id,
		usage: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, totalTokens: 0, cost: { ...ZERO_COST } },
		stopReason: "stop",
		timestamp: Date.now(),
	};

	const signal = options.signal;
	const maxTokens = Math.min(65_536, options.maxTokens ?? model.maxTokens ?? 65_536);
	let chars = 0,
		complete = false,
		block = null;

	function closeBlock() {
		if (!block) return;
		const type = block.type;
		stream.push({
			type: type + "_end",
			contentIndex: partial.content.length - 1,
			content: block[type],
			partial,
		});
		block = null;
	}
	function append(type, delta) {
		if (typeof delta !== "string" || !delta) return;
		chars += delta.length;
		if (chars > maxTokens * 4) throw new AgyLimitError();
		if (block?.type !== type) {
			closeBlock();
			block = { type, [type]: "" };
			partial.content.push(block);
			stream.push({ type: type + "_start", contentIndex: partial.content.length - 1, partial });
		}
		block[type] += delta;
		stream.push({ type: type + "_delta", contentIndex: partial.content.length - 1, delta, partial });
	}
	function onLine(line) {
		if (complete || !line.trimStart().startsWith("{")) return;
		const payload = JSON.parse(line);
		if (payload.event === "step_update") {
			const step = payload.step_update ?? {};
			append("thinking", step.thinking_delta ?? (step.step_type === "thinking" ? step.text_delta : null));
			if (step.step_type === "agent_response") append("text", step.text_delta);
		} else if (payload.event === "result") {
			const result = payload.result ?? {};
			if (result.status !== "SUCCESS") throw new Error(result.error || "CLI_RESULT");
			partial.usage = usageFromAgy(result.usage);
			if (partial.usage.output > maxTokens) throw new AgyLimitError();
			if (!partial.content.some((b) => b.type === "text")) append("text", result.response);
			closeBlock();
			complete = true;
		}
	}
	async function run() {
		try {
			stream.push({ type: "start", partial });
			const content = formatAgyPrompt(context);
			await runAgy(
				binary,
				[
					...agySessionArgs,
					"--input-format",
					"stream-json",
					"--output-format",
					"stream-json",
					"--model",
					model.id,
				],
				{
					signal,
					env: options.env,
					timeoutMs: options.timeoutMs ?? RUN_TIMEOUT_MS,
					input: JSON.stringify({ event: "user", message: { content } }) + "\n",
					onLine,
				},
			);
			if (!complete) throw new Error("CLI_INCOMPLETE");
			stream.push({ type: "done", reason: "stop", message: partial });
		} catch (error) {
			partial.stopReason = signal?.aborted ? "aborted" : "error";
			partial.errorMessage = signal?.aborted
				? "已取消"
				: error instanceof AgyLimitError
					? "Antigravity CLI 输出超出限制。"
					: error.message === "CLI_TIMEOUT"
						? "Antigravity CLI 响应超时，请稍后重试。"
						: friendlyAgyError(error.message);
			stream.push({ type: "error", reason: partial.stopReason, error: partial });
		} finally {
			stream.end();
		}
	}
	void run();
	return stream;
}

export async function registerAntigravityCliProvider(
	runtime,
	{ dataDir, env = process.env, home = homedir(), platform = process.platform, onRefresh } = {},
) {
	if (!runtime || typeof runtime.registerProvider !== "function") return null;
	if (env.AGENT_DISABLE_AGY_CLI === "1") return null;
	const binary = await installedAgy({ env, home, platform });
	if (!binary) return null;

	const cachePath = dataDir ? join(dataDir, CACHE_FILENAME) : null;
	const cached = await readCachedModels(cachePath);

	const register = (models) => {
		if (!models.length) return false;
		runtime.registerProvider(AGY_PROVIDER_ID, {
			name: AGY_DISPLAY_NAME,
			api: AGY_API,
			apiKey: "antigravity-cli-local",
			baseUrl: "local://antigravity-cli",
			streamSimple: (model, context, options) =>
				streamAntigravityCli(binary, model, context, { ...options, env }),
			models,
		});
		return true;
	};

	if (cached) {
		if (register(cached)) onRefresh?.();
		return { binary, models: cached, refreshed: Promise.resolve(cached) };
	}
	const key = cachePath ?? binary;
	if (!refreshes.has(key)) {
		const probe = discoverAgyModels(binary, { cachePath, env }).finally(() => refreshes.delete(key));
		refreshes.set(key, probe);
	}
	const refreshed = refreshes.get(key).then((models) => {
		if (register(models)) onRefresh?.();
		return models;
	});
	return { binary, models: [], refreshed };
}

import { preferences } from "./builtin-skills.mjs";
// Model pipeline for the embedded Pi agent.
//
// App-owned files in AGENT_DATA_DIR (never the user's ~/.pi unless imported):
//   models.json     Pi-format custom providers (OpenAI/Anthropic/Google-compatible endpoints)
//   keys.json       API keys for built-in providers, applied with setRuntimeApiKey (0600)
//   assistant.json  portable thinking, approval and prompt preferences
//   model-choice.json  installation-local provider, model and vision preferences
import { httpError } from "./http.mjs";
import { bindAccess } from "./provider-access.mjs";
import { editProviderFiles, providerEntries } from "./provider-files.mjs";
import { createSerialQueue } from "./serial-queue.mjs";
import { readStoredJSON } from "./stored-json.mjs";
import { mkdir } from "node:fs/promises";
import { homedir } from "node:os";
import { join } from "node:path";
import { isDeepStrictEqual } from "node:util";
import { InMemoryCredentialStore } from "@earendil-works/pi-ai";
import { ModelRuntime, readStoredCredential } from "@earendil-works/pi-coding-agent";
import { Catalog, familyVision } from "./catalog.mjs";
import { AGY_PROVIDER_ID, registerAntigravityCliProvider } from "./antigravity-cli.mjs";
import { entryFrom } from "./usage.mjs";

export const DATA_DIR = process.env.AGENT_DATA_DIR ?? join(homedir(), ".local/share/coursive/agent");
const MODELS = join(DATA_DIR, "models.json");
const AUTH = join(DATA_DIR, "auth.json");
const methods = new Set(["api_key", "oauth", "signed_out"]);
const hasAccount = (credential) =>
	credential?.type === "oauth" &&
	typeof credential.access === "string" &&
	!!credential.access &&
	typeof credential.refresh === "string" &&
	!!credential.refresh &&
	Number.isFinite(credential.expires);
const ACCESS = join(DATA_DIR, "provider-access.json");
const KEYS = join(DATA_DIR, "keys.json");
const PREFS = join(DATA_DIR, "assistant.json");
const DEVICE_CHOICE = join(DATA_DIR, "model-choice.json");
const choiceFields = ["provider", "model", "vision"];
// App-only provider metadata (models.dev link, preset id); kept out of models.json.
const LINKS = join(DATA_DIR, "provider-links.json");
const PI_DIR = join(homedir(), ".pi", "agent");

const APIS = ["openai-completions", "openai-responses", "anthropic-messages", "google-generative-ai"];

async function providerKeys() {
	const keys = await readStoredJSON(KEYS, {});
	if (!Object.values(keys).every((key) => typeof key === "string")) throw new Error("keys.json 格式无效");
	return keys;
}

async function canImport(path) {
	try {
		return !!(await readStoredJSON(path, null));
	} catch {
		// The external CLI is optional. An explicit import rechecks all files.
		return false;
	}
}

// Match the origin rule applied by the embedded daemon's provider grants.
// Queries and URL credentials must never enter a provider description.
function endpointOrigin(raw) {
	if (typeof raw !== "string" || !/^https?:\/\//.test(raw)) return null;
	try {
		const url = new URL(raw);
		return url.username || url.password || url.search || url.hash ? null : url.origin;
	} catch {
		return null;
	}
}

const invalidEndpoint = () => httpError(400, "请填写 http(s) 服务地址，去掉登录信息、查询参数和片段。");
const changedEndpoint = () => httpError(400, "模型服务地址已改变，请重新填写对应的密钥和请求头。");

function buildDiscoverEndpoint(rawBase, api) {
	// URL parsing silently removes dot segments and translates backslashes.
	if (
		typeof rawBase !== "string" ||
		!/^https?:\/\/[^/@\s]+(?:\/|$)/.test(rawBase) ||
		/^https?:\/\/[^/]*:(?:\/|$)/.test(rawBase) ||
		/[\\?#\x00-\x1f\x7f]|%2e|\/\.\.?(?:\/|$)/i.test(rawBase)
	)
		throw invalidEndpoint();
	let parsed;
	try {
		parsed = new URL(rawBase);
	} catch {
		throw invalidEndpoint();
	}
	const { protocol, hostname, port } = parsed;
	if (
		(protocol !== "https:" && protocol !== "http:") ||
		parsed.username ||
		parsed.password ||
		parsed.search ||
		parsed.hash ||
		!hostname ||
		/[@\s\x00-\x1f\x7f]/.test(hostname) ||
		(port && (!/^\d+$/.test(port) || Number(port) < 1 || Number(port) > 65535))
	)
		throw invalidEndpoint();
	const segments = parsed.pathname.split("/").filter(Boolean);
	for (const segment of segments) {
		let decoded;
		try {
			decoded = decodeURIComponent(segment);
		} catch {
			throw invalidEndpoint();
		}
		if (decoded === "." || decoded === ".." || /[\\/\x00-\x1f\x7f]|%2e/i.test(decoded)) throw invalidEndpoint();
	}
	const scheme = protocol === "https:" ? "https:" : "http:";
	const target = new URL(scheme + "//" + hostname);
	target.port = port;
	if (api === "anthropic-messages" && segments.at(-1) !== "v1") segments.push("v1");
	target.pathname = "/" + segments.join("/") + (segments.length ? "/" : "");
	return target;
}

function keyHint(key) {
	if (typeof key !== "string" || !key) return "";
	return key.length > 4 ? "…" + key.slice(-4) : "…";
}

// vision: "provider/model" that transcribes images for text-only chat models.
// approval: "auto" runs operations at once with undo, "ask" makes them cards.
const DEFAULT_PREFS = Object.freeze({
	provider: "",
	model: "",
	thinking: "medium",
	persona: "",
	plainReplies: false,
	autoTitle: true,
	vision: "",
	approval: "auto",
});

function validateStoredPrefs(prefs) {
	if (!["ask", "auto"].includes(prefs.approval)) throw new Error("assistant.json 中的审批模式无效");
	return prefs;
}

// A connection probe is a single text completion. Specialized endpoints can be
// configured and selected explicitly even when they cannot serve that probe.
const specialModel =
	/(?:deep[\s_-]*research|embed(?:ding)?|rerank|(?:^|[^a-z])(?:tts|asr|stt|audio|realtime|transcri(?:be|ption)|whisper|speech|imagen|veo|sora|dall[\s_-]*e|flux|stable[\s_-]*diffusion|video|image)(?:[^a-z]|$)|imagegen|videogen|text.to.(?:image|video|speech))/i;
const lightModel = /(?:^|[^a-z])(?:flash|lite|mini|nano)(?:[^a-z]|$)/i;

function probeModel(models, prices = (m) => m) {
	const label = (m) => m.id + " " + (m.name ?? "");
	const price = (m) => {
		const { cost_in, cost_out } = prices(m);
		return Number.isFinite(cost_in) && Number.isFinite(cost_out) ? cost_in + cost_out : Infinity;
	};
	return models
		.filter((m) => m.id && m.available !== false && !specialModel.test(label(m)))
		.sort(
			(a, b) =>
				Number(lightModel.test(label(b))) - Number(lightModel.test(label(a))) ||
				price(a) - price(b) ||
				a.id.localeCompare(b.id),
		)[0];
}

function modelPrices(m, configured) {
	// Pi fills missing custom prices with zero. Keep the distinction from a declared free model.
	const cost = configured ? configured.cost : m.cost;
	return { cost_in: cost?.input ?? null, cost_out: cost?.output ?? null };
}

function probeFailure(error) {
	const message = typeof error === "string" ? error : (error?.message ?? "");
	const status = Number(error?.status ?? error?.statusCode ?? message.match(/\b(401|403|404|429)\b/)?.[1]);
	return Object.assign(new Error("测试模型请求失败"), { status: [401, 403, 404, 429].includes(status) ? status : 502 });
}

// Pi restores cached models even during setRuntimeApiKey. Guard the provider
// readers before that first overlay, including the reader used by SDK snapshots.
/** @param {ModelRuntime} runtime */
function bindCatalogOrigins(runtime, customIds) {
	const origins = new Map();
	const trusted = (model) =>
		!origins.has(model.provider) || endpointOrigin(model.baseUrl) === origins.get(model.provider);
	for (const provider of runtime.getProviders()) {
		if (provider.refreshModelsAuth !== "configured" || customIds.has(provider.id)) continue;
		const origin = endpointOrigin(provider.baseUrl);
		if (!origin) {
			// Without a fixed origin only the provider's shipped models are trusted.
			provider.refreshModels = undefined;
			continue;
		}
		origins.set(provider.id, origin);
		const chat = provider.getModels.bind(provider);
		const all = provider.getAllModels?.bind(provider);
		provider.getModels = () => chat().filter(trusted);
		if (all) provider.getAllModels = () => all().filter(trusted);
	}
	return (model) => {
		if (!trusted(model)) throw changedEndpoint();
	};
}

// Pi marks public pi.dev catalogs as "configured". Other refresh hooks may
// contact a provider's own service with credentials (OpenRouter, Radius).
/** @param {ModelRuntime} runtime */
async function builtinCatalogProviders(runtime, method, customIds) {
	const checks = runtime.getProviders().map(async ({ id, refreshModels, refreshModelsAuth }) => {
		if (
			customIds.has(id) ||
			!refreshModels ||
			refreshModelsAuth !== "configured" ||
			(id === "openai" && method === "signed_out")
		)
			return;
		// With refreshOnCreate off, stored and environment auth aren't in the snapshot yet.
		const auth = await runtime.checkAuth(id).catch(() => undefined);
		if (auth && (id !== "openai" || auth.type === method)) return id;
	});
	return (await Promise.all(checks)).filter((id) => id !== undefined);
}

export class ModelPipeline {
	/** @type {import("@earendil-works/pi-coding-agent").ModelRuntime} */
	runtime = /** @type {any} */ (null); // set by init()
	/** @type {import("./usage.mjs").UsageLedger | undefined} */
	usage;
	/** @type {{provider: string, model: string, thinking: string, persona: string, plainReplies: boolean, autoTitle: boolean, vision: string, approval: string}} */
	prefs = { ...DEFAULT_PREFS };
	#queueProviders = createSerialQueue();
	#discovery = new Map();
	#piDir;
	#customModels = new Map();
	#catalogController = new AbortController();
	/** @type {string[]} */
	#catalogProviders = [];
	/** @type {Promise<void> | undefined} */
	#forcedRefresh;
	#queuePrefs = createSerialQueue();
	/** @type {string | null} */
	#prefsError = null;
	/** @type {string | null} */
	#accessError = null;
	/** @type {string | null} */
	#providerError = null;
	listeners = new Set();
	catalog = new Catalog(DATA_DIR);

	constructor({ piDir = PI_DIR } = {}) {
		this.#piDir = piDir;
	}

	async init() {
		await mkdir(DATA_DIR, { recursive: true });
		try {
			await this.#savePrefs(() => null, false);
		} catch {
			// A damaged file cannot authorize automatic actions. Keep the host
			// available so its configuration error can be shown in Settings.
			this.prefs = { ...DEFAULT_PREFS, approval: "ask" };
			this.#prefsError = "无法读取助手偏好或本机模型选择，暂时使用询问模式。请检查文件后重试。";
		}
		await this.rebuild();
	}

	onChange(fn) {
		this.listeners.add(fn);
		return () => this.listeners.delete(fn);
	}

	async rebuild() {
		this.#catalogController.abort();
		const controller = new AbortController();
		this.#catalogController = controller;
		this.#catalogProviders = [];
		this.#forcedRefresh = undefined;
		const runtime = await ModelRuntime.create({
			authPath: AUTH,
			modelsPath: MODELS,
			modelsStorePath: join(DATA_DIR, "models-store.json"),
			refreshOnCreate: false,
		});
		// refreshOnCreate is false. The new runtime has no auth snapshot yet.
		const previous = readStoredCredential("openai", AUTH);
		let method;
		/** @type {string | null} */
		let accessError = null;
		try {
			const access = await readStoredJSON(ACCESS, {});
			if (Object.hasOwn(access, "openai") && !methods.has(access.openai)) throw new Error("invalid method");
			method = access.openai ?? (previous?.type === "oauth" ? "oauth" : "api_key");
		} catch {
			// Never guess a paid billing method when the saved choice is unreadable.
			method = "signed_out";
			accessError = "无法读取 provider-access.json，已暂停 OpenAI 连接。请修复本机的认证方式文件后重试。";
			console.warn(accessError);
		}
		/** @type {string | null} */
		let providerError = null;
		let customModels = new Map();
		const customIds = new Set();
		try {
			const custom = providerEntries(await readStoredJSON(MODELS, {}));
			for (const id of Object.keys(custom)) customIds.add(id);
			customModels = new Map(
				Object.entries(custom).flatMap(([id, p]) => (p.models ?? []).map((m) => [id + "/" + m.id, m])),
			);
		} catch {
			providerError = "无法读取 models.json，已暂停模型调用。请检查本机模型配置后重试。";
		}
		// Pi's registerProvider starts an unscoped offline refresh. Limit that
		// pass to extensions so it can't supersede a built-in request or restore
		// a signed-out provider. Built-in refreshes below always name their IDs.
		const refresh = runtime.refresh.bind(runtime);
		runtime.refresh = (options) =>
			options?.allowNetwork === false && !options.providers
				? refresh({ ...options, providers: runtime.getRegisteredProviderIds() })
				: refresh(options);
		// Pi recomposes models.json over the base provider on every key change.
		// A reused ID needs the original base without its public catalog hook.
		let builtins;
		for (const id of customIds) {
			if (runtime.getProvider(id)?.refreshModelsAuth !== "configured") continue;
			builtins ??= await this.loginRuntime();
			const base = builtins.getProvider(id);
			if (base) runtime.registerNativeProvider({ ...base, refreshModels: undefined });
		}
		const checkOrigin = bindCatalogOrigins(runtime, customIds);
		try {
			for (const [provider, key] of Object.entries(await providerKeys())) {
				if (provider === "openai" && method !== "api_key") continue;
				if (key) await runtime.setRuntimeApiKey(provider, key);
			}
		} catch {
			// Never fall through to a different saved credential after partial setup.
			providerError = "无法载入 keys.json，已暂停模型调用。请检查本机密钥文件后重试。";
		}
		void registerAntigravityCliProvider(runtime, {
			dataDir: DATA_DIR,
			onRefresh: () => {
				if (!controller.signal.aborted && this.runtime === runtime) for (const fn of this.listeners) fn();
			},
		})
			.then((reg) => reg?.refreshed)
			.catch(() => {
				// Optional CLI registration cannot change the selected paid provider.
			});
		const providers = await builtinCatalogProviders(runtime, method, customIds);
		if (providers.length) await runtime.refresh({ allowNetwork: false, providers, signal: controller.signal });
		if (controller.signal.aborted) return;
		bindAccess(runtime, method, checkOrigin);
		this.#providerError = providerError;
		this.#accessError = accessError;
		this.#customModels = customModels;
		this.#catalogProviders = providers;
		this.openaiMethod = method;
		this.runtime = runtime;
		for (const fn of this.listeners) fn();
		void this.refreshBuiltinCatalog().catch(() => {
			// Catalog updates are optional. Keep serving the locally restored models.
		});
	}

	/** @param {{force?: boolean, signal?: AbortSignal}} [options] */
	async refreshBuiltinCatalog({ force = false, signal } = {}) {
		const runtime = this.runtime;
		const providers = this.#catalogProviders;
		if (!runtime || !providers.length || process.env.PI_OFFLINE !== undefined) return;
		const lifetime = this.#catalogController.signal;
		const refreshSignal = signal ? AbortSignal.any([lifetime, signal]) : lifetime;
		if (refreshSignal.aborted) return;
		if (this.#forcedRefresh) return this.#forcedRefresh;
		const snapshot = () => providers.map((id) => runtime.getModels(id));
		const before = snapshot();
		const pending = runtime.refresh({ allowNetwork: true, providers, force, signal: refreshSignal }).then(() => {
			if (this.runtime === runtime && !refreshSignal.aborted && !isDeepStrictEqual(before, snapshot())) {
				for (const fn of this.listeners) fn();
			}
		});
		if (force) this.#forcedRefresh = pending;
		try {
			await pending;
		} finally {
			if (this.#forcedRefresh === pending) this.#forcedRefresh = undefined;
		}
	}

	close() {
		this.#catalogController.abort();
	}

	#availableProbe(models) {
		return probeModel(models, (m) => modelPrices(m, this.#customModels.get(m.provider + "/" + m.id)));
	}

	/** An explicit preference stays authoritative even while its model is unavailable. */
	async currentModel() {
		if (this.#providerError) return undefined;
		const rt = this.runtime;
		const { provider, model } = this.prefs;
		const available = await rt.getAvailable();
		const picked = provider && model ? available.find((m) => m.provider === provider && m.id === model) : undefined;
		if (provider || model) return picked;
		const eligible = available.filter((m) => m.provider !== AGY_PROVIDER_ID);
		return this.#availableProbe(eligible);
	}

	/** The configured vision model, when it is usable and accepts images. */
	async visionModel() {
		if (this.#providerError) return undefined;
		const v = this.prefs.vision ?? "";
		const at = v.indexOf("/");
		if (at <= 0) return undefined;
		const available = await this.runtime.getAvailable();
		return available.find(
			(m) => m.provider === v.slice(0, at) && m.id === v.slice(at + 1) && (m.input ?? []).includes("image"),
		);
	}

	async describe() {
		const rt = this.runtime;
		const keys = this.#providerError ? {} : await providerKeys();
		const custom = this.#providerError ? {} : providerEntries(await readStoredJSON(MODELS, {}));
		const links = await readStoredJSON(LINKS, {});
		const available = new Set((this.#providerError ? [] : await rt.getAvailable()).map((m) => `${m.provider}/${m.id}`));
		const providers = rt.getProviders().map((p) => {
			const status = rt.getProviderAuthStatus(p.id);
			const c = custom[p.id];
			const baseUrl = c?.baseUrl ?? p.baseUrl;
			const configured = new Map((c?.models ?? []).map((m) => [m.id, m]));
			const models = rt.getModels(p.id).map((m) => ({
				id: m.id,
				name: m.name ?? m.id,
				reasoning: !!m.reasoning,
				vision: (m.input ?? []).includes("image"),
				context_window: m.contextWindow ?? 0,
				max_tokens: m.maxTokens ?? 0,
				...modelPrices(m, configured.get(m.id)),
				cache_read: m.cost?.cacheRead ?? null,
				available: available.has(`${p.id}/${m.id}`),
			}));
			return {
				test_model: probeModel(models)?.id ?? null,
				id: p.id,
				name: p.name ?? p.id,
				base_url: endpointOrigin(baseUrl) ? baseUrl : "",
				api: c?.api ?? "",
				custom: !!c,
				catalog_id: links[p.id]?.catalogId ?? "",
				configured:
					!this.#providerError &&
					!!status?.configured &&
					(p.id !== "openai" ||
						(this.openaiMethod !== "signed_out" && (this.openaiMethod === "oauth") === rt.isUsingOAuth("openai"))),
				access_method: p.id === "openai" ? this.openaiMethod : (status?.source ?? ""),
				auth_source: status?.source ?? "",
				key_hint: keyHint(keys[p.id] ?? (typeof c?.apiKey === "string" && !c.apiKey.startsWith("$") ? c.apiKey : "")),
				models,
			};
		});
		providers.sort(
			(a, b) =>
				Number(b.configured) - Number(a.configured) ||
				Number(b.custom) - Number(a.custom) ||
				a.name.localeCompare(b.name),
		);
		const cur = await this.currentModel();
		return {
			providers,
			apis: APIS,
			selected: cur
				? {
						provider: cur.provider,
						model: cur.id,
						reasoning: !!cur.reasoning,
						vision: (cur.input ?? []).includes("image"),
						available: true,
					}
				: this.prefs.provider && this.prefs.model
					? { provider: this.prefs.provider, model: this.prefs.model, available: false }
					: null,
			vision_ready: !!(await this.visionModel()),
			prefs: this.prefs,
			catalog_updated: this.catalog.fetchedAt || null,
			pi_cli_available: await canImport(join(this.#piDir, "models.json")),
			error:
				this.#prefsError ??
				this.#accessError ??
				this.#providerError ??
				(rt.getError() ? "无法读取模型配置，请检查 models.json。" : null),
		};
	}

	async setPrefs(patch) {
		const allowed = [
			"provider",
			"model",
			"thinking",
			"persona",
			"autoTitle",
			"vision",
			"approval",
			"socratic",
			"plainReplies",
		];
		if ("plainReplies" in patch && typeof patch.plainReplies !== "boolean")
			throw Object.assign(new Error("plainReplies 必须为布尔值"), { status: 400 });
		if ("socratic" in patch) patch = { ...patch, socratic: preferences(patch.socratic) };
		if ("approval" in patch && !["ask", "auto"].includes(patch.approval))
			throw Object.assign(new Error("approval 只能是 ask 或 auto"), { status: 400 });
		const changes = Object.fromEntries(allowed.filter((k) => Object.hasOwn(patch, k)).map((k) => [k, patch[k]]));
		await this.#savePrefs(() => changes);
	}

	#savePrefs(changesFor, notify = true) {
		return this.#queuePrefs(async () => {
			await mkdir(DATA_DIR, { recursive: true });
			// This migration must survive a later failed portable edit: the daemon
			// may already have observed the private file and installed a peer's prefs.
			await editProviderFiles({ choice: DEVICE_CHOICE }, async ({ choice }) => {
				if (Object.keys(choice).length) return;
				const legacy = await readStoredJSON(PREFS, {});
				choice.version = 1;
				for (const key of choiceFields) choice[key] = legacy[key] ?? DEFAULT_PREFS[key];
			});
			this.prefs = await editProviderFiles({ choice: DEVICE_CHOICE, shared: PREFS }, ({ choice, shared }) => {
				if (choice.version !== 1) throw new Error("本机模型选择的文件版本无效");
				const current = { ...DEFAULT_PREFS, ...shared };
				for (const key of choiceFields) current[key] = choice[key] ?? DEFAULT_PREFS[key];
				const changes = changesFor(current);
				if (changes) Object.assign(current, changes);
				validateStoredPrefs(current);
				for (const key of choiceFields) {
					choice[key] = current[key];
					delete shared[key];
				}
				for (const [key, value] of Object.entries(changes ?? {})) {
					if (!choiceFields.includes(key)) shared[key] = value;
				}
				return current;
			});
			this.#prefsError = null;
			if (notify) for (const fn of this.listeners) fn();
		});
	}

	#updateProviders(paths, edit, afterPublish) {
		return this.#queueProviders(async () => {
			await mkdir(DATA_DIR, { recursive: true });
			const result = await editProviderFiles(paths, edit, afterPublish);
			await this.rebuild();
			return result;
		});
	}

	// A login attempt must not replace live credentials or consult the old
	// billing filter while checking the new account's catalog.
	loginRuntime() {
		return ModelRuntime.create({
			credentials: new InMemoryCredentialStore(),
			modelsPath: null,
			allowModelNetwork: false,
			refreshOnCreate: false,
		});
	}

	async chooseOpenAI(method, account) {
		if (!methods.has(method)) throw Object.assign(new Error("认证方式无效"), { status: 400 });
		if (method === "signed_out") return this.#disconnect(false);
		const files = { access: ACCESS, keys: KEYS };
		if (method === "oauth") files.auth = AUTH;
		await this.#updateProviders(files, ({ access, keys, auth }) => {
			if (method === "api_key" && !keys.openai) throw Object.assign(new Error("请先填写 API Key"), { status: 400 });
			if (method === "oauth") {
				if (!hasAccount(account ?? auth.openai))
					throw Object.assign(new Error("请先登录 ChatGPT 账号"), { status: 401 });
				if (account) auth.openai = account;
			}
			access.openai = method;
		});
	}

	#disconnect(forgetKey) {
		return this.#updateProviders(
			{ access: ACCESS, keys: KEYS },
			({ access, keys }) => {
				access.openai = "signed_out";
				if (forgetKey) delete keys.openai;
			},
			() => this.runtime.logout("openai"),
		);
	}

	async setKey(provider, apiKey) {
		if (provider === "openai" && !apiKey) return this.#disconnect(true);
		const paths = { keys: KEYS };
		if (provider === "openai") paths.access = ACCESS;
		await this.#updateProviders(paths, ({ keys, access }) => {
			if (provider === "openai") access.openai = "api_key";
			if (apiKey) keys[provider] = apiKey;
			else delete keys[provider];
		});
	}

	/** Add or replace a custom compatible endpoint. */
	async upsertProvider({ id, baseUrl, api, apiKey, headers, models, catalogId }) {
		// Invalid input is the caller's problem, not a server fault: the app shows
		// this message, so it must arrive as 400 rather than an opaque 500.
		if (!/^[a-z0-9][a-z0-9._-]{0,40}$/i.test(id ?? ""))
			throw httpError(400, "提供商 ID 只能包含字母、数字、点、下划线和短横线");
		if (!APIS.includes(api)) throw httpError(400, `不支持的 API 类型: ${api}`);
		const origin = endpointOrigin(baseUrl);
		if (!origin) throw invalidEndpoint();
		const list = (models ?? []).filter((m) => m?.id);
		if (!list.length) throw httpError(400, "至少填写一个模型 ID");
		const files = { models: MODELS, links: LINKS, keys: KEYS };
		await this.#updateProviders(files, async ({ models: file, links, keys }) => {
			// The embedded daemon supplies one scoped reference in the model record.
			// A legacy key override must not shadow that reference on the next call.
			if (String(process.platform) === "ios") delete keys[id];
			const prev = Object.hasOwn(file.providers, id) ? file.providers[id] : {};
			const previous = prev.baseUrl ?? this.runtime?.getProviders().find((p) => p.id === id)?.baseUrl;
			if (
				endpointOrigin(previous) !== origin &&
				(keys[id] ||
					(apiKey === undefined && prev.apiKey && prev.apiKey !== "none") ||
					(!headers && Object.keys(prev.headers ?? {}).length))
			)
				throw changedEndpoint();
			if (catalogId) links[id] = { ...links[id], catalogId };
			const hint = catalogId ?? links[id]?.catalogId;
			file.providers[id] = {
				...prev,
				baseUrl,
				api,
				apiKey: apiKey === undefined ? prev.apiKey : apiKey || "none",
				...(headers ? { headers } : {}),
				models: await Promise.all(
					list.map(async (m) => {
						// Fill gaps from models.dev so context limits and prices are known.
						/** @type {any} */
						const c = (await this.catalog.lookup(m.id, hint)) ?? {};
						const pick = (a, b) => (a !== undefined && a !== null && a !== "" && a !== 0 ? a : b);
						const ctx = Number(pick(m.context_window, c.context_window)) || 0;
						const out = Number(pick(m.max_tokens, c.max_tokens)) || 0;
						const cin = m.cost_in ?? c.cost_in;
						const cout = m.cost_out ?? c.cost_out;
						return {
							id: m.id,
							...(pick(m.name, c.name) && pick(m.name, c.name) !== m.id ? { name: pick(m.name, c.name) } : {}),
							reasoning: m.reasoning ?? c.reasoning ?? false,
							input: (m.vision ?? c.vision ?? familyVision(m.id)) ? ["text", "image"] : ["text"],
							...(ctx ? { contextWindow: ctx } : {}),
							...(out ? { maxTokens: out } : {}),
							...(cin != null && cout != null
								? {
										cost: {
											input: Number(cin),
											output: Number(cout),
											cacheRead: Number(pick(m.cache_read, c.cache_read) ?? 0),
											cacheWrite: Number(pick(m.cache_write, c.cache_write) ?? 0),
										},
									}
								: {}),
						};
					}),
				),
			};
		});
	}

	async removeProvider(id) {
		await this.#updateProviders({ models: MODELS, links: LINKS, keys: KEYS }, ({ models, links, keys }) => {
			delete models.providers[id];
			delete links[id];
			delete keys[id];
		});
	}

	/** Copy custom providers and API keys from the Pi CLI (~/.pi/agent). */
	async importPiCli() {
		const source = (file) => readStoredJSON(join(this.#piDir, file), {});
		let settings;
		return this.#updateProviders(
			{ models: MODELS, keys: KEYS },
			async ({ models, keys }) => {
				const providers = providerEntries(await source("models.json"));
				const auth = await source("auth.json");
				settings = await source("settings.json");
				models.providers = { ...models.providers, ...providers };
				let keyCount = 0;
				for (const [id, cred] of Object.entries(auth)) {
					const key =
						typeof cred === "string" ? cred : cred?.type === "api_key" ? (cred.key ?? cred.apiKey) : undefined;
					if (key) {
						keys[id] = key;
						keyCount++;
					}
				}
				return { providers: Object.keys(providers).length, keys: keyCount };
			},
			async () => {
				if (settings.defaultProvider && settings.defaultModel) {
					await this.#savePrefs(
						(current) =>
							current.provider
								? null
								: {
										provider: settings.defaultProvider,
										model: settings.defaultModel,
									},
						false,
					);
				}
			},
		);
	}

	/** List model IDs an endpoint offers (OpenAI / Anthropic / Gemini model APIs). */
	async discover({ baseUrl, api, apiKey, provider, catalogId }) {
		if (provider) {
			const custom = providerEntries(await readStoredJSON(MODELS, {}))[provider];
			const saved = custom?.baseUrl ?? this.runtime?.getProviders().find((p) => p.id === provider)?.baseUrl;
			if (
				endpointOrigin(saved) &&
				(!baseUrl || (typeof baseUrl === "string" && baseUrl.replace(/\/+$/, "") === saved.replace(/\/+$/, "")))
			) {
				baseUrl = saved;
			}
			api ||= custom?.api;
			if (!apiKey && (provider !== "openai" || this.openaiMethod === "api_key")) {
				const keys = await providerKeys();
				const key =
					(Object.hasOwn(keys, provider) && keys[provider]) ||
					(typeof custom?.apiKey === "string" && !custom.apiKey.startsWith("$") ? custom.apiKey : "");
				if (key && key !== "none") {
					if (!endpointOrigin(saved) || endpointOrigin(saved) !== endpointOrigin(baseUrl)) throw changedEndpoint();
					apiKey = key;
				}
			}
		}
		const target = buildDiscoverEndpoint(baseUrl, api);
		const headers = { Accept: "application/json" };
		if (api === "anthropic-messages") {
			if (apiKey) headers["x-api-key"] = apiKey;
			headers["anthropic-version"] = "2023-06-01";
		} else if (api !== "google-generative-ai" && apiKey && apiKey !== "none") {
			headers.Authorization = `Bearer ${apiKey}`;
		}
		// Bind this probe to its validated collection, including for an unsaved provider.
		const grant = Symbol();
		this.#discovery.set(grant, target);
		const res = await this.#fetchModels(grant, headers, api === "google-generative-ai" ? apiKey : null).catch(() => {
			throw httpError(502, "无法获取模型列表，请检查服务地址和网络连接。");
		});
		if (!res.ok) {
			// Error bodies may echo credentials or request headers.
			await res.body?.cancel();
			throw httpError(502, `无法获取模型列表（HTTP ${res.status}）`);
		}
		const text = await res.text();
		let data;
		try {
			data = JSON.parse(text);
		} catch {
			throw new Error("服务返回的不是 JSON");
		}
		const list = data.data ?? data.models ?? (Array.isArray(data) ? data : []);
		const ids = list
			.map((m) => (typeof m === "string" ? m : (m.id ?? m.name ?? "")).replace(/^models\//, ""))
			.filter(Boolean);
		const hint =
			catalogId ?? (provider ? (await readStoredJSON(LINKS, {}))[provider]?.catalogId : undefined) ?? provider;
		return Promise.all(
			[...new Set(ids)]
				.sort()
				.map(async (id) => ({ id, ...((await this.catalog.lookup(id, hint)) ?? { name: id, known: false }) })),
		);
	}

	async #fetchModels(grant, headers, key) {
		const stored = this.#discovery.get(grant);
		this.#discovery.delete(grant);
		if (!stored) throw invalidEndpoint();
		const url = new URL("models", stored);
		if (url.origin !== stored.origin) throw invalidEndpoint();
		if (key) url.searchParams.set("key", key);
		return fetch(url, { headers, redirect: "error", signal: AbortSignal.timeout(20_000) });
	}

	/** Round-trip a tiny request to verify credentials and endpoint. */
	async test(provider, model) {
		if (this.#providerError) throw httpError(409, this.#providerError);
		const rt = this.runtime;
		let m;
		if (model !== undefined) {
			m = typeof model === "string" && model.length > 0 && rt.getModel(provider, model);
			if (!m) throw Object.assign(new Error("指定的测试模型不可用，请重新选择模型"), { status: 404 });
		} else {
			const available = await rt.getAvailable(provider);
			m = this.#availableProbe(available);
			if (!m) throw new Error("没有适合自动测试的文本模型，请自行选择模型");
		}
		const t0 = Date.now();
		let res;
		try {
			res = await rt.completeSimple(
				m,
				{ messages: [{ role: "user", content: [{ type: "text", text: "Reply with: ok" }], timestamp: Date.now() }] },
				{ signal: AbortSignal.timeout(30_000), maxTokens: 64, maxRetries: 0 },
			);
		} catch (error) {
			throw probeFailure(error);
		}
		this.usage?.record(entryFrom(res, { purpose: "test" }));
		if (res.stopReason === "error") throw probeFailure(res.errorMessage);
		const reply = res.content
			.filter((c) => c.type === "text")
			.map((c) => c.text)
			.join("")
			.trim();
		return { model: `${m.provider}/${m.id}`, latency_ms: Date.now() - t0, reply: reply.slice(0, 80) };
	}
}

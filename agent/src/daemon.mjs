// Minimal client for the daemon API (the agent's only data source).
import { AsyncLocalStorage } from "node:async_hooks";

const BASE = process.env.COURSIVE_URL ?? "http://127.0.0.1:0";
const session = process.env.COURSIVE_LIBRARY_SESSION;
const sessionHeaders = session ? { "X-Coursive-Library": session } : {};
const TOKEN = process.env.COURSIVE_TOKEN ?? "";
// Session scopes, task write grants and index installs take this host's own
// key, which the processes its tools start do not inherit.
const HOST = { "X-Coursive-Host-Key": process.env.COURSIVE_HOST_KEY ?? "" };
delete process.env.COURSIVE_HOST_KEY;

const scheduledToken = process.env.COURSIVE_SCHEDULED_TOKEN;
delete process.env.COURSIVE_SCHEDULED_TOKEN;
const scheduledAccess = new AsyncLocalStorage();

export function withScheduledAccess(run) {
	return scheduledAccess.run(true, run);
}

function requestToken() {
	if (!scheduledAccess.getStore()) return TOKEN;
	if (!scheduledToken) throw new Error("Scheduled daemon credential unavailable");
	return scheduledToken;
}

// Only the error envelope is common. Successful binary responses stay streamed.
async function requireSuccess(response, fallback = `HTTP ${response.status}`) {
	if (response.ok) return;
	let message = fallback;
	try {
		const chunks = [];
		let size = 0;
		for await (const chunk of response.body) {
			size += chunk.length;
			if (size > 64 * 1024) break;
			chunks.push(chunk);
		}
		if (size <= 64 * 1024) {
			const error = JSON.parse(Buffer.concat(chunks).toString())?.error;
			if (typeof error === "string" && error.length) message = error;
		}
	} catch {
		// Proxies can return an empty, interrupted or non-JSON body.
	}
	throw Object.assign(new Error(message), { status: response.status });
}

async function request(method, path, body, headers, signal) {
	signal?.throwIfAborted();
	const deadline = AbortSignal.timeout(60_000);
	const res = await fetch(BASE + path, {
		method,
		headers: {
			Authorization: `Bearer ${requestToken()}`,
			"Content-Type": "application/json",
			...sessionHeaders,
			...headers,
		},
		body,
		signal: signal ? AbortSignal.any([signal, deadline]) : deadline,
	});
	const text = await res.text();
	let data;
	try {
		data = text ? JSON.parse(text) : null;
	} catch {
		data = text;
	}
	if (!res.ok) {
		const error =
			typeof data?.error === "string" && data.error ? data.error : `daemon ${method} ${path}: HTTP ${res.status}`;
		throw Object.assign(new Error(error), {
			status: res.status,
			retryable: data?.retryable === true,
		});
	}
	return data;
}

/** @type {(method: string, path: string, body?: any, options?: {signal?: AbortSignal}) => Promise<any>} */
export const api = async (method, path, body, { signal } = {}) =>
	request(method, path, JSON.stringify(body), undefined, signal);

export const get = (path, options) => api("GET", path, undefined, options);

/** A request to a route only the assistant host may call. */
export const hostApi = async (method, path, body) =>
	request(method, path, body === undefined ? undefined : JSON.stringify(body), HOST);

export const scheduleItemPath = (id) => `/api/schedule/${encodeURIComponent(id)}`;

export const timelinePath = (id) => `/api/lectures/${encodeURIComponent(id)}/timeline`;

export async function saveConfirmedTimeline(request, id, text, base) {
	if (!Array.isArray(base)) throw Object.assign(new Error("大纲缺少可核对的原版本"), { status: 409 });
	try {
		return await request("PUT", timelinePath(id) + "/confirmed", { text, base });
	} catch (error) {
		if (error.status === 404 || error.status === 405) {
			throw Object.assign(new Error("当前 Coursive 版本不支持校验大纲版本，请更新后重试"), { status: 409 });
		}
		throw error;
	}
}

const conversationPath = (id) => "/api/agent/conversations/" + encodeURIComponent(id);
export const conversationStore = {
	list: () => hostApi("GET", "/api/agent/conversations"),
	read: (id) => hostApi("GET", conversationPath(id)),
	write: (id, update) => hostApi("PUT", conversationPath(id), update),
	remove: (id, revision) => hostApi("DELETE", conversationPath(id) + "?revision=" + encodeURIComponent(revision)),
};

// The daemon serializes a single conversation change with sync and restore.
export function commitSessionKind(id, kind) {
	const path = `/api/agent/session-metadata/${encodeURIComponent(id)}`;
	if (kind) return hostApi("PUT", path, kind);
	return hostApi("DELETE", path);
}

export function commitTaskIndex(revision, content) {
	return request("PUT", "/api/agent/task-index", content, {
		...HOST,
		...(revision === null ? { "If-None-Match": "*" } : { "If-Match": `"${revision}"` }),
	});
}

/** Fetch binary content (an image) from daemon. */
export async function fetchBytes(
	path,
	/** @type {{maxBytes?: number, signal?: AbortSignal, post?: any}} */ { maxBytes = Infinity, signal, post } = {},
) {
	const res = await fetch(BASE + path, {
		...(post ? { method: "POST", body: JSON.stringify(post) } : {}),
		headers: { Authorization: `Bearer ${requestToken()}` },
		signal: AbortSignal.any([signal ?? new AbortController().signal, AbortSignal.timeout(60_000)]),
	});
	await requireSuccess(res);
	const chunks = [];
	let size = 0;
	for await (const chunk of res.body ?? []) {
		size += chunk.length;
		if (size > maxBytes) throw new Error("选中图像超过大小限制，请缩小选区");
		chunks.push(chunk);
	}
	return {
		bytes: Buffer.concat(chunks, size),
		mimeType: (res.headers.get("content-type") ?? "image/jpeg").split(";")[0],
	};
}

export const canvasPath = (id) => "/api/canvases/" + encodeURIComponent(id);
export const lectureCanvasId = async (lectureId, call = api) => {
	const { lecture } = await call("GET", "/api/lectures/" + encodeURIComponent(lectureId));
	if (!lecture?.canvasId || lecture.id !== lectureId) throw new Error("找不到此课次的画布");
	return lecture.canvasId;
};
export const studyCanvasPath = (id) => canvasPath(id) + "/document";
export const readStudyCanvas = (id) => get(studyCanvasPath(id));
export const saveStudyCanvas = (id, document) => api("PUT", studyCanvasPath(id), document);
export const readStudyPDFPage = (id, source, page) =>
	get(`${canvasPath(id)}/pdf-page?source=${encodeURIComponent(source)}&page=${page}`);

export const cancelStudyMediaTask = (id, task) => api("DELETE", `${canvasPath(id)}/media/${encodeURIComponent(task)}`);

export const searchStudySources = (lecture, query) => api("POST", `${canvasPath(lecture)}/sources/search`, { query });
export const bindCanvasSession = (id, session) =>
	hostApi("PUT", canvasPath(id) + "/sessions/" + encodeURIComponent(session));

// The assistant may report progress. Only the app presents a destination
// challenge and approves uploads. Keep both the challenge and page text local.
export async function documentParseProgress(canvas, task) {
	const status = await get(`${canvasPath(canvas)}/media/${encodeURIComponent(task)}`);
	return { state: status.state, awaitingReview: Boolean(status.review) };
}

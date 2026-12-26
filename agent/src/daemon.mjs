// Minimal client for the daemon daemon API (the agent's only data source).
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
		headers: { Authorization: `Bearer ${requestToken()}`, "Content-Type": "application/json", ...sessionHeaders, ...headers },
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
		const error = typeof data?.error === "string" && data.error ? data.error : `daemon ${method} ${path}: HTTP ${res.status}`;
		throw Object.assign(new Error(error), {
			status: res.status,
			retryable: data?.retryable === true,
		});
	}
	return data;
}

export const api = async (method, path, body, { signal } = {}) => request(method, path, JSON.stringify(body), undefined, signal);

export const get = (path, options) => api("GET", path, undefined, options);

/** A request to a route only the assistant host may call. */
export const hostApi = async (method, path, body) => request(method, path, body === undefined ? undefined : JSON.stringify(body), HOST);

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
export async function fetchBytes(path, { maxBytes = Infinity, signal, post } = {}) {
	const res = await fetch(BASE + path, { ...(post?{method:"POST",body:JSON.stringify(post)}:{}), headers: { Authorization: `Bearer ${requestToken()}` }, signal: AbortSignal.any([signal ?? new AbortController().signal, AbortSignal.timeout(60_000)]) });
	await requireSuccess(res);
	const chunks = [];
	let size = 0;
	for await (const chunk of res.body) {
		size += chunk.length;
		if (size > maxBytes) throw new Error("选中图像超过大小限制，请缩小选区");
		chunks.push(chunk);
	}
	return { bytes: Buffer.concat(chunks, size), mimeType: (res.headers.get("content-type") ?? "image/jpeg").split(";")[0] };
}


// Library catalog and non-destructive transcript review sidecars (including
// completed/total checkpoints and a rejected-candidate count).
export const libraryCatalog = (courseId) => get('/api/library/catalog'+(courseId ? '?course_id='+encodeURIComponent(courseId) : ''));
// Human UI operations; intentionally absent from general assistant tools.
export const createLocalCourse = (title, teacher = '') => api('POST', '/api/local-courses', {title, teacher});
export async function importLocalVideo(course, name, bytes) {
	const response = await fetch(`${BASE}/api/courses/${encodeURIComponent(course)}/local-videos?name=${encodeURIComponent(name)}`, {
		method: 'POST', headers: {Authorization: `Bearer ${requestToken()}`, 'Content-Type': 'application/octet-stream'}, body: bytes, signal: AbortSignal.timeout(600_000),
	});
	await requireSuccess(response);
	return response.json();
}
export const readStudyConversation = (lecture,id) => get(`${canvasPath(lecture)}/conversations/${encodeURIComponent(id)}`);
export const saveStudyConversation = (lecture,id,data) => api('PUT',`${canvasPath(lecture)}/conversations/${encodeURIComponent(id)}`,data);
export const importStudyMaterial = (lecture,path) => api('POST',`${canvasPath(lecture)}/material`,{path});
// The human UI saves documents; scoped canvas tools only read bound sources (spec 0021).
export const canvasPath = (id) => '/api/canvases/' + encodeURIComponent(id);
export const resolveLibraryLink = uri => get('/api/links/resolve?uri=' + encodeURIComponent(uri));
export const materialFilePath = id => '/api/materials/' + encodeURIComponent(id) + '/file';
export const canvasSummary = id => get(canvasPath(id));
export const lectureCanvasId = async (lectureId, call = api) => {
 const {lecture} = await call("GET", "/api/lectures/" + encodeURIComponent(lectureId));
 if (!lecture?.canvasId || lecture.id !== lectureId) throw new Error("找不到此课次的画布");
 return lecture.canvasId;
};
export const studyCanvasPath = (id) => canvasPath(id) + '/document';
export const readStudyCanvas = (id) => get(studyCanvasPath(id));
export const readStudyContext = (id, selection) => api('POST',`${canvasPath(id)}/context`,selection);
// Dedicated, selection-scoped canvas runs; these helpers do not extend general chat tools.
export const canvasRunPath = (id = '') => `/agent/canvas/runs${id ? `/${encodeURIComponent(id)}` : ''}`;
// Pass through version-4 objects[].quarter_turns, sources and page-bound ink;
// the daemon validates transforms and format-8 position locks and rejects downgrades.
export const saveStudyCanvas = (id, document) => api('PUT', studyCanvasPath(id), document);
export const importStudyCourseware = (id, path) => api('POST', `${canvasPath(id)}/assets?path=${encodeURIComponent(path)}`, {});
export async function importStudyAsset(id, name, bytes) {
	const response = await fetch(`${BASE}${canvasPath(id)}/assets?name=${encodeURIComponent(name)}`, {
		method: 'POST', headers: { Authorization: `Bearer ${requestToken()}`, 'Content-Type': 'application/octet-stream' }, body: bytes, signal: AbortSignal.timeout(180_000),
	});
	await requireSuccess(response);
	return response.json();
}
export const transcriptReviewPath = (id) => `/api/lectures/${encodeURIComponent(id)}/transcript-review`;
export const readTranscriptReview = (id) => get(transcriptReviewPath(id));
export const saveTranscriptReview = (id, review) => api('PUT',transcriptReviewPath(id),review);
export const dismissTranscriptSuggestion = (id, suggestionId) => api('PATCH',transcriptReviewPath(id),{suggestion_id:suggestionId});

export const readStudyPDFPage = (id,source,page) => get(`${canvasPath(id)}/pdf-page?source=${encodeURIComponent(source)}&page=${page}`);

export const prepareStudyMedia = (id,query) => api('POST',`${canvasPath(id)}/media`,query);
export const readStudyMediaTask = (id,task) => get(`${canvasPath(id)}/media/${encodeURIComponent(task)}`);
export const cancelStudyMediaTask = (id,task) => api('DELETE',`${canvasPath(id)}/media/${encodeURIComponent(task)}`);

export const studyMediaFilePath = (id,object) => `${canvasPath(id)}/media-file/${encodeURIComponent(object)}`;

// Folder sync configuration is user-operated; assistant access is read-only.
export async function folderSyncStatus() { return api("GET", "/api/sync"); }

// Version-2 snapshots and course-only evidence. No general assistant permission change.
export const readStudyAttachment = (lecture,id) => get(`${canvasPath(lecture)}/attachments/${encodeURIComponent(id)}`);
export const searchStudySources = (lecture,query) => api('POST',`${canvasPath(lecture)}/sources/search`,{query});
export const readStudySource = (lecture,source,offset=0,limit=12000) => api('POST',`${canvasPath(lecture)}/sources/read`,{source,offset,limit});
export const resolveStudySource = (lecture,source) => api('POST',`${canvasPath(lecture)}/sources/resolve`,{source});
export async function uploadStudyAttachment(lecture,bytes,selection){
 const form=new FormData();form.append('image',new Blob([bytes],{type:'image/png'}),'selection.png');form.append('selection',JSON.stringify(selection));
 const response=await fetch(`${BASE}${canvasPath(lecture)}/attachments`,{method:'POST',headers:{Authorization:`Bearer ${requestToken()}`},body:form,signal:AbortSignal.timeout(60000)});
 const result=await response.json();if(!response.ok)throw new Error(result.error??`HTTP ${response.status}`);return result;
}

// Human-created notebooks are independent of lecture workspaces.
export const listNotebooks = async (courseId = '') => (await listCanvases({packId:courseId})).filter(c=>c.kind==="notebook");
export const createNotebook = (title, courseId = '') => createCanvas(title,courseId?[courseId]:[]);
export const readNotebookCanvas = (id) => get(canvasPath(id) + '/document');
export const saveNotebookCanvas = (id, document) => api('PUT', canvasPath(id) + '/document', document);
export const notebookPDFPage = (id, source, page) => get(`${canvasPath(id)}/pdf-page?${new URLSearchParams({source, page:String(page)})}`);
// Encode the complete opaque identifier as a single segment.
const searchParams = (q) => new URLSearchParams(Object.entries(q).filter(([, v]) => v !== undefined && v !== '').map(([k, v]) => [k, String(v)])).toString();
export const listCanvases = ({ packId, q, limit, offset } = {}) => get('/api/canvases?' + searchParams({ pack_id: packId, q, limit, offset }));
export const createCanvas = (title = '', pack_ids = []) => api('POST', '/api/canvases', { title, pack_ids });
export const patchCanvas = (id, changes) => api('PATCH', canvasPath(id), changes);
export const deleteCanvas = (id, { onlyEmpty = false } = {}) => api('DELETE', canvasPath(id) + (onlyEmpty ? '?only_empty=1' : ''));
// Copies a card of another canvas into id's files; the caller places and saves it.
export const previewPortal = (id, link) => api('GET', canvasPath(id) + '/reference?' + new URLSearchParams({ link }));
export const transferSelection = (id, graph) => api('POST', canvasPath(id) + '/transfer', graph);
export const layoutCanvas = (id, layout) => api('POST', canvasPath(id) + '/layout', layout);
export const forkCard = (id, sourceCanvasId, sourceCardId) => api('POST', canvasPath(id) + '/fork-card', { source_canvas_id: sourceCanvasId, source_card_id: sourceCardId });
// Short card, connection and file inventory for an optional viewport.
export function canvasManifest(id, viewport, maxBytes) {
  const query = new URLSearchParams();
  if (Array.isArray(viewport) && viewport.length === 4 && Array.from(viewport).every(Number.isFinite)) {
    for (const [index, name] of ['x', 'y', 'w', 'h'].entries()) {
      query.set(name, String(viewport[index]));
    }
  }
  if (maxBytes !== undefined) query.set('max_bytes', String(maxBytes));
  return get(canvasPath(id) + '/manifest' + (query.size ? '?' + query : ''));
}
export const canvasSessions = id => get(canvasPath(id)+"/sessions");
export const bindCanvasSession = (id,session) => hostApi("PUT",canvasPath(id)+"/sessions/"+encodeURIComponent(session));

// Card notes kept with a canvas; never a source to cite.
export const canvasMemory = (id) => get(canvasPath(id) + '/memory');
export const patchCardMemory = (id, card, patch) => api('PATCH', canvasPath(id) + '/memory/cards/' + encodeURIComponent(card), patch);
export const unifiedSearch = (q, { canvasId, packId, limit, folders = false } = {}) => get('/api/unified-search?' + searchParams({ q, folders: folders ? 1 : undefined, canvas_id: canvasId, pack_id: packId, limit }));
// .coursive packages: export returns the zip bytes, import opens one as a new notebook.
export async function exportCanvasBundle(id, { media = false, mode = media ? "archive" : "share", revision, base } = {}) {
 if (!["share", "private", "archive"].includes(mode)) throw new Error("Unknown bundle mode");
 const query = new URLSearchParams({ mode });
 if(revision!==undefined)query.set("revision",String(revision));
 if(base)query.set("base",base);
	const res = await fetch(`${BASE}${canvasPath(id)}/bundle${query.size?'?'+query:''}`, { headers: { Authorization: `Bearer ${requestToken()}` }, signal: AbortSignal.timeout(600_000) });
	await requireSuccess(res);
	return Buffer.from(await res.arrayBuffer());
}
export async function importCanvasBundle(bytes) {
	const response = await fetch(`${BASE}/api/canvases/import-bundle`, {
		method: 'POST', headers: { Authorization: `Bearer ${requestToken()}`, 'Content-Type': 'application/octet-stream' }, body: bytes, signal: AbortSignal.timeout(600_000),
	});
	await requireSuccess(response);
	return response.json();
}
export async function importNotebookAsset(id, name, bytes, {paged = false} = {}) {
 const response = await fetch(`${BASE}${canvasPath(id)}/assets?name=${encodeURIComponent(name)}${paged ? "&paged=1" : ""}`, {method:'POST',headers:{Authorization:`Bearer ${requestToken()}`,'Content-Type':'application/octet-stream'},body:bytes, signal:AbortSignal.timeout(180_000)});
 const result = await response.json();
 if (!response.ok) throw new Error(result.error ?? `HTTP ${response.status}`);
 return result;
}

// Keep object metadata such as content_scale and position_locked when
// forwarding the complete canvas document.

// The assistant may report progress. Only the app presents a destination
// challenge and approves uploads. Keep both the challenge and page text local.
export async function documentParseProgress(canvas, task) {
 const status = await get(`${canvasPath(canvas)}/media/${encodeURIComponent(task)}`);
 return {state: status.state, awaitingReview: Boolean(status.review)};
}

export const listSpaces = () => get("/api/spaces");
export const changeSpace = (id, action, options = {}) =>
 api("POST", `/api/spaces/${encodeURIComponent(id)}`, {action, canvasId: options.canvasId, path: options.path, confirm: options.confirm === true});

// Owner control API. This client is intentionally outside the model tool list.
export const upgradeStatus = () => get("/api/upgrade/status");
export const preflightLibrary = (source) => api("POST", "/api/upgrade/preflight", {source});
export const importLibrary = (source) => api("POST", "/api/upgrade/start", {source});
export const quiesced = (operationId, ready = true) => api("POST", "/api/upgrade/" + encodeURIComponent(operationId) + "/quiesced", {ready});
export const cleanupLibraryBackup = ({libraryId, epoch}, confirm) => api("POST", "/api/upgrade/cleanup", {libraryId, epoch, confirm});

export const folderVersion = 5;
export async function replicationStatus() {
  const status = await get("/api/sync");
  if (status.folderVersion !== folderVersion) throw new Error("Unsupported replication format");
  return status;
}

// UI-only owner action. Pairing invitations must never enter a model tool result.
export const startSyncHost = (usb = false) => api("POST", "/api/sync/host", {usb});
export const restoreLectureVideo = id => api("POST", `/api/lectures/${encodeURIComponent(id)}/restore-video`, {});
export const videoRecovery = (id, cancel = false) => api(cancel ? "DELETE" : "GET", `/api/video-recovery/${encodeURIComponent(id)}`);

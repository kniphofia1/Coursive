import { AsyncLocalStorage } from "node:async_hooks";

export const HOST_API_VERSION = "3.1.0";

export const PERMISSIONS = {
	"library.read": "读取课程资料",
	"library.write": "写入笔记、练习和日程",
	views: "在对话中显示交互视图",
	localhost: "连接本机程序",
	exec: "启动本机程序",
	workspace: "在课程库中创建工作目录",
	network: "访问网络",
	folder: "读写你选择的文件夹",
};
export const CATEGORIES = { notes: "笔记", visualize: "可视化", review: "复习", programming: "编程", connector: "连接器", tutor: "学习方式", assignment: "作业" };
export const SURFACES = ["note.toolbar", "lecture.menu", "course.menu", "schedule.item", "assignment.actions", "composer.plus"];
export const bad = (message, status = 400) => Object.assign(new Error(message), { status });
export const PRIVATE = 0o600;
export const ID = /^[a-z][a-z0-9-]{1,31}$/;
// Ids that would shadow plugin routes (host.mjs).
export const RESERVED = new Set(["catalog", "catalogs", "install", "third-party"]);
export const NAME = /^[a-z][a-z0-9_]{0,39}$/;
export const SEMVER = /^(\d+)\.(\d+)\.(\d+)(?:-[0-9A-Za-z.-]+)?$/;
export const MAX_VIEW_BYTES = 256 * 1024;
export const ACTION_TIMEOUT_MS = 60_000;

// The abort signal of the action whose code is running (it follows awaits),
// so the Coursive API refuses work an action attempts after it timed out.
export const actionScope = new AsyncLocalStorage();

export function checkNotTimedOut() {
	if (actionScope.getStore()?.aborted) throw bad("插件动作已超时，后续操作已取消", 504);
}

// Set while a plugin tool runs in a scheduled task (it follows awaits), so the
// Coursive API refuses the plugin's own persistent writes there.
export const taskScope = new AsyncLocalStorage();
export const toolCourse = new AsyncLocalStorage();

export function checkNotInTask() {
	if (taskScope.getStore()) throw new Error("定时任务里插件不能写入自己的存储");
}
export const MAX_PLAYBOOK = 12_000;
export const MAX_CATALOG_BYTES = 1024 * 1024;
export const MAX_CATALOG_ENTRIES = 500;
// Permissions that cannot change anything outside the conversation.
export const READ_ONLY = new Set(["library.read", "views"]);

// daemon routes plugins may call, by method; * is one path segment.
export const DAEMON_ROUTES = {
	GET: [
		"/api/courses",
		"/api/courses/*/lectures",
		"/api/lectures/*",
		"/api/lectures/*/slides",
		"/api/lectures/*/transcript",
		"/api/lectures/*/timeline",
		"/api/lectures/*/courseware",
		"/api/lectures/*/courseware/text",
		"/api/lectures/*/courseware/search",
		"/api/recent",
		"/api/search",
		"/api/notes",
		"/api/notes/*",
		"/api/activity",
		"/api/activity/day",
		"/api/quizzes",
		"/api/quizzes/*",
		"/api/schedule",
	],
	POST: ["/api/lectures/*/bookmarks", "/api/quizzes", "/api/quizzes/*/attempts", "/api/schedule"],
	PUT: ["/api/notes", "/api/lectures/*/timeline"],
	PATCH: ["/api/schedule/*"],
	DELETE: ["/api/notes/*", "/api/quizzes/*", "/api/schedule/*", "/api/lectures/*/timeline"],
};

/**
 * Whether a plugin may call daemon with method and path. The path must already
 * be in normal form (no dot segments, encoded slashes or dots, backslashes or
 * empty segments) so the route checked is the route daemon serves.
 */
export function daemonRoute(method, path, course) {
	if (typeof path !== "string" || path.length > 2048 || /[\\#\s\x00-\x1f\x7f]/.test(path)) return false;
	const q = path.indexOf("?");
	const pathname = q < 0 ? path : path.slice(0, q);
	if (/%(2e|2f|5c)/i.test(pathname)) return false;
	let url;
	try {
		url = new URL(path, "http://daemon");
	} catch {
		return false;
	}
	if (url.origin !== "http://daemon" || url.pathname !== pathname) return false;
	const segs = pathname.split("/");
	if (!course && ["courses", "lectures"].includes(segs[2])) return false;
	if (segs[0] !== "" || segs.slice(1).some((x) => !x || x === "." || x === "..")) return false;
	return (DAEMON_ROUTES[method] ?? []).some((r) => {
		const parts = r.split("/");
		return parts.length === segs.length && parts.every((x, i) => x === "*" || x === segs[i]);
	});
}

// Reads a response body, refusing more than max bytes.

import { createHash } from "node:crypto";
import { existsSync } from "node:fs";
import { lstat, readdir, readFile, realpath, stat } from "node:fs/promises";
import { extname, join, relative, sep } from "node:path";
import { bad } from "./policy.mjs";
import { compareVersions } from "./manifest.mjs";

// The static resources of a `web-ui` runtime (docs/specs/0032-ui-extension-protocol.md,
// Isolated Web UI): the file types a page may ship and the size the daemon
// inlines into one page.
const WEB_TYPES = {
	".js": "text/javascript",
	".css": "text/css",
	".json": "application/json",
	".txt": "text/plain",
	".svg": "image/svg+xml",
	".png": "image/png",
	".jpg": "image/jpeg",
	".jpeg": "image/jpeg",
	".gif": "image/gif",
	".webp": "image/webp",
	".woff2": "font/woff2",
};
const MAX_WEB_FILES = 64;
const MAX_WEB_FILE = 256 * 1024;
const MAX_WEB_BYTES = 512 * 1024;
export async function packageIndex(dir, prefix = "", files = Object.create(null)) {
	if (!(await lstat(join(dir, prefix))).isDirectory()) throw bad("插件包包含符号链接或特殊文件");
	for (const item of await readdir(join(dir, prefix), { withFileTypes: true })) {
		if (item.name.includes("\\") || /^[a-z]:/i.test(item.name)) throw bad("插件文件路径无效");
		const path = prefix + item.name;
		if (item.isDirectory()) await packageIndex(dir, path + "/", files);
		else if (item.isFile()) files[path] = createHash("sha256").update(await readFile(join(dir, path))).digest("hex");
		else throw bad("插件包包含符号链接或特殊文件");
	}
	return files;
}
export function verifyFiles(expected, actual) {
	if (!expected || Object.keys(expected).length !== Object.keys(actual).length ||
			Object.keys(actual).some(path => !Object.hasOwn(expected, path) || expected[path] !== actual[path])) throw bad("插件包与校验记录不一致，请重新安装", 409);
}

export function missingGrants(manifest, installation) {
	const missing = new Set(manifest.permissions.filter(p => !installation.granted.includes(p)));
	for (const [permission, key] of [["network", "hosts"], ["exec", "exec"]]) {
		const approved = installation[key];
		if (manifest[key].some(name => !Array.isArray(approved) || !approved.includes(name))) missing.add(permission);
	}
	return [...missing];
}

export function approval(manifest, files) {
	return { granted: [...manifest.permissions], hosts: [...manifest.hosts], exec: [...manifest.exec], files };
}

export function checkVersion(manifest, old) {
	if (old && compareVersions(manifest.version, old.version) < 0) throw bad("不能降级插件，以免丢失设置", 409);
}

export async function matchesInstallation(dir, files) {
	try {
		verifyFiles(files, await packageIndex(dir));
		return true;
	} catch {
		return false;
	}
}
/**
 * Reads a web-ui resource directory: regular files of a known type only, no
 * symlink and nothing outside the package, within the size caps. A path is
 * package-relative with "/" separators.
 */
export async function readWeb(dir, root) {
	const base = join(dir, root);
	const st = await lstat(base).catch(() => null);
	if (!st?.isDirectory()) throw bad(`找不到网页资源目录 ${root}`);
	if (!(await realpath(base)).startsWith((await realpath(dir)) + sep)) throw bad(`网页资源目录 ${root} 在插件目录之外`);
	const out = [];
	let total = 0;
	const walk = async (rel) => {
		for (const d of await readdir(join(base, rel), { withFileTypes: true })) {
			const at = rel ? `${rel}/${d.name}` : d.name;
			const path = `${root}/${at}`;
			if (d.isSymbolicLink()) throw bad(`网页资源 ${path} 是符号链接`);
			if (d.isDirectory()) {
				await walk(at);
				continue;
			}
			if (!d.isFile()) throw bad(`网页资源 ${path} 不是普通文件`);
			const type = WEB_TYPES[extname(d.name).toLowerCase()];
			if (!type) throw bad(`网页资源 ${path} 的类型不受支持`);
			if (out.length >= MAX_WEB_FILES) throw bad(`网页资源超过 ${MAX_WEB_FILES} 个文件`);
			const bytes = await readFile(join(base, at));
			if (bytes.length > MAX_WEB_FILE) throw bad(`网页资源 ${path} 超过 ${MAX_WEB_FILE / 1024} KB`);
			total += bytes.length;
			if (total > MAX_WEB_BYTES) throw bad(`网页资源合计超过 ${MAX_WEB_BYTES / 1024} KB`);
			out.push({ path, type, bytes, sha256: createHash("sha256").update(bytes).digest("hex") });
		}
	};
	await walk("");
	return out.sort((a, b) => (a.path < b.path ? -1 : 1));
}

/** The install index of a web-ui resource directory: path → sha256, or null without one. */
export async function webIndex(dir, root) {
	if (!root) return null;
	return Object.fromEntries((await readWeb(dir, root)).map((f) => [f.path, f.sha256]));
}

/** Reads SKILL.md files: `paths` are directories holding SKILL.md, or .md files. */
export async function readSkills(dir, paths) {
	const out = [];
	for (const p of paths) {
		const base = join(dir, p);
		const files = [];
		try {
			const st = await stat(base);
			if (st.isFile()) files.push(base);
			else if (existsSync(join(base, "SKILL.md"))) files.push(join(base, "SKILL.md"));
			else for (const d of await readdir(base, { withFileTypes: true })) if (d.isDirectory() && existsSync(join(base, d.name, "SKILL.md"))) files.push(join(base, d.name, "SKILL.md"));
		} catch {
			throw new Error(`找不到技能 ${p}`);
		}
		for (const f of files) {
			const text = await readFile(f, "utf8");
			const fm = /^---\n([\s\S]*?)\n---\n?/.exec(text);
			const field = (k) => fm && new RegExp(`^${k}:\\s*(.+)$`, "m").exec(fm[1])?.[1].trim().replace(/^["']|["']$/g, "");
			out.push({ name: field("name") || p, description: field("description") || "", body: (fm ? text.slice(fm[0].length) : text).trim() });
		}
	}
	return out;
}

import { Buffer } from "buffer";
import * as storage from "./storage.mjs";

export async function readFile(path, options) {
	return storage.fromBytes(storage.cached(path) ?? (await storage.call("read", path)), options);
}
export async function writeFile(path, data, options) {
	storage.forget(path);
	await storage.call("write", path, {
		bytes: storage.bytes(data, options),
		exclusive: options?.flag?.includes("x"),
	});
}
export async function appendFile(path, data, options) {
	storage.forget(path);
	await storage.call("append", path, { bytes: storage.bytes(data, options) });
}
export async function stat(path) {
	return storage.entry(await storage.call("stat", path));
}
export const lstat = stat;
export async function access(path) {
	await stat(path);
}
export async function realpath(path) {
	if ((await stat(path)).isSymbolicLink())
		throw Object.assign(new Error("Symbolic links are not supported"), { code: "EACCES" });
	return path;
}
export async function mkdir(path, options) {
	if (path === "/agent" && options?.recursive) return;
	await storage.call("mkdir", path, { recursive: options?.recursive });
}
export async function readdir(path, options) {
	const entries = await storage.call("list", path);
	return entries.map((item) => (options?.withFileTypes ? storage.entry(item) : item.name));
}
export async function rename(from, to) {
	storage.forget(from);
	storage.forget(to);
	await storage.call("rename", from, { to });
}
export async function rm(path, options) {
	storage.forget(path);
	try {
		await storage.call("remove", path, { recursive: options?.recursive });
	} catch (e) {
		if (!options?.force || e.code !== "ENOENT") throw e;
	}
}
export const unlink = rm;
export const rmdir = rm;
export async function chmod(path) {
	await access(path);
} // Daemon creates private files at 0600.
export async function mkdtemp(prefix) {
	const path = prefix + crypto.randomUUID();
	await mkdir(path);
	return path;
}
export async function cp(from, to, options) {
	const info = await lstat(from);
	if (info.isDirectory() && options?.recursive) {
		await mkdir(to, { recursive: true });
		for (const name of await readdir(from)) await cp(from + "/" + name, to + "/" + name, options);
	} else if (info.isFile()) await writeFile(to, await readFile(from));
	else throw new Error("Unsupported file type");
}
export async function open(path, flag = "r") {
	if (flag.includes("w")) await writeFile(path, Buffer.alloc(0), { flag });
	else if (flag.includes("a")) await appendFile(path, Buffer.alloc(0));
	else await access(path);
	let closed = false,
		position = 0;
	function check() {
		if (closed) throw new Error("File is closed");
	}
	return {
		async read(buffer, offset = 0, length = buffer.length - offset, at = null) {
			check();
			const data = Buffer.from(
				await storage.call("read", path, { offset: at ?? position, length }),
				"base64",
			);
			data.copy(buffer, offset);
			if (at === null) position += data.length;
			return { bytesRead: data.length, buffer };
		},
		async readFile(options) {
			check();
			return readFile(path, options);
		},
		async writeFile(data, options) {
			check();
			return writeFile(path, data, options);
		},
		async appendFile(data, options) {
			check();
			if (!flag.includes("a")) throw new Error("File is not open for append");
			return appendFile(path, data, options);
		},
		async stat() {
			check();
			return stat(path);
		},
		async chmod() {
			check();
		},
		async sync() {
			check();
		},
		async close() {
			closed = true;
		},
	};
}
export default {
	readFile,
	writeFile,
	appendFile,
	stat,
	lstat,
	access,
	realpath,
	mkdir,
	readdir,
	rename,
	rm,
	unlink,
	rmdir,
	chmod,
	mkdtemp,
	cp,
	open,
};

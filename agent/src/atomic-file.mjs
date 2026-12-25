import { randomUUID } from "node:crypto";
import { open, rename, rm } from "node:fs/promises";
import { dirname, join, resolve } from "node:path";

const pending = new Map();

// A producer runs when its submission reaches the front of this path’s queue.
// It may read the published file to compute its replacement.
export async function replaceFile(path, contents, mode = 0o600) {
	const target = resolve(path);
	const previous = pending.get(target);
	const write = async () => {
		const bytes = typeof contents === "function" ? await contents() : contents;
		const temp = join(dirname(target), ".coursive-" + randomUUID() + ".tmp");
		const file = await open(temp, "wx", mode);
		try {
			try {
				await file.writeFile(bytes);
				await file.chmod(mode);
				await file.sync();
			} finally {
				await file.close();
			}
			await rename(temp, target);
		} catch (error) {
			await rm(temp, { force: true });
			throw error;
		}
	};
	const next = previous ? previous.then(write, write) : write();
	pending.set(target, next);
	try {
		await next;
	} finally {
		if (pending.get(target) === next) pending.delete(target);
	}
}

// Owners closing a store can discard it once all previously submitted writes finish.
export async function settleFileWrites(path) {
	// The submitter observes any failure. Closing waits for completion only.
	await pending.get(resolve(path))?.catch(() => {});
}

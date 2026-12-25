// Pi owns branch semantics. The supervised daemon owns the only durable
// transcript, including the owner, atomic replacement, and its revision.
import { SessionManager } from "@earendil-works/pi-coding-agent";
import { conversationStore } from "./daemon.mjs";

export class Sessions {
	#state = new WeakMap();

	constructor(cwd, store = conversationStore) {
		this.cwd = cwd;
		this.store = store;
	}

	async list() {
		const rows = await this.store.list();
		return rows.map(({ conversationId, modified, ...row }) =>
			({ ...row, id: conversationId, modified: new Date(modified) }));
	}

	async find(id) {
		try {
			const row = await this.store.read(id);
			if (row.conversationId !== id) throw new Error("会话标识不匹配");
			return row;
		} catch (error) {
			if (error.status === 404) return undefined;
			throw error;
		}
	}

	async *logs() {
		for (const { id } of await this.list()) {
			const row = await this.find(id);
			if (row) yield row.log;
		}
	}

	open(row) {
		const entries = row.log.split("\n").filter((line) => line.trim()).map((line) => JSON.parse(line));
		if (entries[0]?.type !== "session" || entries[0].id !== row.conversationId) {
			throw new Error("会话标识不匹配");
		}
		const manager = SessionManager.inMemory(this.cwd, undefined, entries);
		return this.#track(manager, row);
	}

	create(courseId = "") {
		return this.#track(SessionManager.inMemory(this.cwd), { courseId, revision: "" });
	}

	#track(manager, { revision, courseId }) {
		this.#state.set(manager, { revision, courseId, pending: Promise.resolve() });
		return manager;
	}

	// A stream can finish another tool round before the previous write
	// completed. Each save observes the predecessor's acknowledged revision.
	save(manager) {
		const state = this.#state.get(manager);
		if (!state) throw new Error("会话尚未绑定");
		const entries = manager.getEntries();
		if (!entries.some((entry) => entry.type === "message")) return state.pending;
		const header = { ...manager.getHeader(), cwd: "." };
		const log = [header, ...entries].map((entry) => JSON.stringify(entry)).join("\n") + "\n";
		const id = manager.getSessionId();
		const publish = async () => {
			if (state.saved === log) return;
			const result = await this.store.write(id, { revision: state.revision, courseId: state.courseId, log });
			state.revision = result.revision;
			state.saved = log;
		};
		state.pending = state.pending.then(publish, publish);
		return state.pending;
	}

	async remove(id, manager) {
		const state = this.#state.get(manager);
		if (state) await state.pending;
		const revision = state ? state.revision : (await this.find(id))?.revision;
		if (revision) await this.store.remove(id, revision);
	}
}

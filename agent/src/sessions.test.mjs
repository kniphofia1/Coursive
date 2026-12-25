import assert from "node:assert/strict";
import { mkdtemp, writeFile, readFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { SessionManager } from "@earendil-works/pi-coding-agent";
import { Sessions } from "./sessions.mjs";

/** A conversation file as another device wrote it, with that device's library as cwd. */
async function syncedSession(dir, id, cwd) {
	const at = new Date().toISOString();
	const lines = [
		{ type: "session", version: 3, id, timestamp: at, cwd },
		{ type: "message", id: "m1", parentId: null, timestamp: at, message: { role: "user", content: "第三讲讲了什么", timestamp: Date.now() } },
	];
	const path = join(dir, `${at.replace(/[:.]/g, "-")}_${id}.jsonl`);
	await writeFile(path, lines.map((l) => JSON.stringify(l)).join("\n") + "\n");
	return path;
}

test("a conversation synced from another device is listed, found and continues in this library", async () => {
	const dir = await mkdtemp(join(tmpdir(), "sessions-"));
	const here = await mkdtemp(join(tmpdir(), "library-"));
	const path = await syncedSession(dir, "phone-1", "/data/user/0/io.github.walkerkiller.coursive/files/Coursive");
	// What Pi does on its own: the other device's conversation is invisible.
	assert.equal(SessionManager.findById(here, "phone-1", dir), undefined);

	const log = await readFile(path,"utf8");
	const row = {conversationId:"phone-1",spaceId:"home",log,revision:"old"};
	const s = new Sessions(here,{
		list: async () => [row],
		read: async id => {
			if (id===row.conversationId) return row;
			throw Object.assign(new Error("missing"),{status:404});
		},
	});
	assert.deepEqual((await s.list()).map((x) => x.id), ["phone-1"]);
	assert.equal(await s.find("phone-1"), row);
	assert.equal(await s.find("missing"), undefined);
	const sm = s.open(row);
	assert.equal(sm.getSessionId(), "phone-1");
	assert.equal(sm.getCwd(), here);
	assert.equal(sm.getBranch().filter((e) => e.type === "message").length, 1);
});

test("turn checkpoints use the last acknowledged revision and keep all siblings", async () => {
	const requests = [];
	const sessions = new Sessions("/tmp",{
		async write(id,change) {
			requests.push({id,...change});
			return {revision: String(requests.length)};
		},
	});
	const manager = sessions.create("course-opaque");
	const first=manager.appendMessage({role:"user",content:"a",timestamp:1});
	const a=sessions.save(manager);
	manager.appendMessage({role:"user",content:"b",timestamp:2});
	const b=sessions.save(manager);
	manager.branch(first);
	manager.appendMessage({role:"user",content:"c",timestamp:3});
	await Promise.all([a,b,sessions.save(manager)]);
	assert.deepEqual(requests.map(x=>x.revision),["","1","2"]);
	assert.ok(requests.every(x=>x.courseId==="course-opaque"&&x.id===manager.getSessionId()));
	const reopened=sessions.open({conversationId:manager.getSessionId(),log:requests[2].log,revision:"3"});
	assert.deepEqual(reopened.getEntries().map(e=>e.message.content),["a","b","c"]);
	assert.deepEqual(reopened.getBranch().map(e=>e.message.content),["a","c"]);
	assert.throws(()=>sessions.open({conversationId:"other",log:requests[2].log}));
});

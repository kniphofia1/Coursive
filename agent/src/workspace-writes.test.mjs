import assert from "node:assert/strict";
import {test} from "node:test";
import {createTools} from "./tools.mjs";
import {runOp} from "./operate.mjs";

test("personal schedule and note edits show the change, revalidate and reverse it", async () => {
	const item={id:"s",source:"user",kind:"exam",course_id:"c",title:"考试",due_date:"2026-12-01",due_time:"",done:false};
	const note={id:"n",source:"user",title:"讲义",course_id:"c",body:"旧段落"};
	const originalFetch=globalThis.fetch;
	const reads = [];
	globalThis.fetch = async (url, options) => {
		reads.push([options.method, new URL(url).pathname]);
		return Response.json(url.endsWith("/schedule/s") ? item : note);
	};
	const conv={course_id:"c",lastUser:"修改讲义，调整考试日程"};
	const tools=createTools(conv,{}, {act:async p=>({...p,content:[]})});
	const tool=name=>tools.find(t=>t.name===name);
	try {
		const edit=await tool("update_schedule").execute("1",{id:"s",due_date:"2026-12-05"});
		assert.equal(edit.forceConfirm,true);
		assert.deepEqual(reads, [["GET", "/api/schedule/s"]]);
		const deps = { api: async (method, path, { base, ...patch }) => {
			assert.equal(method, "PATCH");
			assert.equal(path, "/api/schedule/s");
			if (Object.entries(base).some(([key, value]) => item[key] !== value))
				throw Object.assign(new Error("日程已变化"), { status: 409 });
			return Object.assign(item, patch);
		} };
		await runOp(JSON.parse(JSON.stringify(edit.op)),deps);
		assert.equal(item.due_date,"2026-12-05");
		item.due_date="2026-12-09";
		await assert.rejects(runOp(edit.undo,deps),/日程已变化/);
		item.due_date="2026-12-05";
		await runOp(edit.undo,deps);
		assert.equal(item.due_date,"2026-12-01");
		await assert.rejects(runOp({ ...edit.op, expected: undefined }, deps), { status: 409 });
		const save=await tool("save_note").execute("2",{note_id:"n",replace:true,title:"讲义",body:"新段落"});
		assert.equal(save.forceConfirm,true);
		assert.deepEqual(save.lines,["讲义","− 旧段落","+ 新段落"]);
		assert.equal(save.undo.note.body,"旧段落");
		assert.equal(save.undo.note.base_body,"新段落");
		assert.equal(save.op.note.base_title, "讲义");
		assert.equal(save.undo.note.base_title, "讲义");
		for (const op of [save.op, save.undo]) {
			const old = structuredClone(op);
			delete old.note.base_title;
			await runOp(old, { api: async (method, path, input) => {
				assert.equal(input.base_title, "讲义");
				return input;
			} });
			assert.equal(old.note.base_title, undefined);
		}
		delete note.body; // The daemon omits an empty body.
		const empty = await tool("save_note").execute("empty", {note_id:"n", replace:true, title:"讲义", body:"第一段"});
		assert.equal(empty.op.note.base_body, "");
		const fresh=await tool("save_note").execute("3",{body:"新",title:"新笔记"});
		assert.equal(fresh.forceConfirm,true);
		assert.match(fresh.lines.join(" "),/无法.*撤销/);
	} finally {globalThis.fetch=originalFetch;}
});

test("stored learning-platform confirmation and undo use the daemon guard without a fallback", async () => {
	const id = "lms:demo/main:work";
	const item = { id, source: "lms", kind: "homework", title: "作业", course_id: "", due_date: "2026-12-01", due_time: "", done: false };
	const originalFetch = globalThis.fetch;
	const path = `/api/schedule/${encodeURIComponent(id)}`;
	globalThis.fetch = async (url, options) => {
		assert.equal(options.method, "GET");
		assert.equal(new URL(url).pathname, path);
		return Response.json(item);
	};
	try {
		const tools = createTools({}, {}, { act: async (proposal) => proposal });
		const { forceConfirm, op, undo } = await tools.find((tool) => tool.name === "update_schedule").execute("1", { id, done: true });
		assert.equal(forceConfirm, true);
		const calls = [];
		for (const saved of [op, undo]) {
			await runOp(JSON.parse(JSON.stringify(saved)), { api: async (...args) => { calls.push(args); } });
		}
		const { id: _id, ...base } = item;
		assert.deepEqual(calls, [
			["PATCH", path, { done: true, base }],
			["PATCH", path, { done: false, base: { ...base, done: true } }],
		]);
		let attempts = 0;
		await assert.rejects(runOp(undo, { api: async () => {
			attempts++;
			throw Object.assign(new Error("作业已变化，请重新查看"), { status: 409 });
		} }), { status: 409 });
		assert.equal(attempts, 1);
	} finally {
		globalThis.fetch = originalFetch;
	}
});

test("unconfirmed schedule edits carry the baseline and refuse user-owned items", async () => {
	const item = { id: "item", source: "user", kind: "task", course_id: "", title: "复习", due_date: "2026-12-01", due_time: "", done: false };
	const originalFetch = globalThis.fetch;
	const calls = [];
	const { id, ...base } = item;
	let conflict = true;
	globalThis.fetch = async (url, options) => {
		assert.equal(new URL(url).pathname, "/api/schedule/item");
		calls.push(options.method);
		if (options.method === "GET") return Response.json(item);
		assert.deepEqual(JSON.parse(options.body), { done: true, base: { ...base, source: "agent" } });
		return conflict
			? Response.json({ error: "日程已变化" }, { status: 409 })
			: Response.json({ ...item, done: true });
	};
	try {
		const tool = createTools({}, {}).find((entry) => entry.name === "update_schedule");
		await assert.rejects(tool.execute("1", { id, done: true }), /需要用户通过确认卡/);
		assert.deepEqual(calls, ["GET"]);
		item.source = "agent";
		await assert.rejects(tool.execute("2", { id, done: true }), { status: 409 });
		assert.deepEqual(calls, ["GET", "GET", "PATCH"]);
		conflict = false;
		const applied = await tool.execute("3", { id, done: true });
		assert.equal(applied.details.schedule.done, true);
		assert.deepEqual(calls, ["GET", "GET", "PATCH", "GET", "PATCH"]);
	} finally {
		globalThis.fetch = originalFetch;
	}
});

test("confirmed schedule removal carries the snapshot from current and stored cards", async () => {
	const base = { id: "exam", source: "agent", title: "复习" };
	const calls = [];
	const deps = { api: async (...args) => { calls.push(args); return { ok: true }; } };
	for (const snapshot of [base, JSON.stringify(base)]) {
		const op = { type: "delete_schedule", id: base.id, base: snapshot };
		assert.deepEqual(await runOp(op, deps), { ok: true });
	}
	assert.deepEqual(calls, Array.from({ length: 2 }, () => ["POST", "/api/schedule/exam/confirmed-delete", { base }]));
	await assert.rejects(runOp({ type: "delete_schedule", id: "other", base }, deps), { status: 409 });
	await assert.rejects(runOp({ type: "delete_schedule", id: base.id, base }, {
		api: async () => { throw Object.assign(new Error("route missing"), { status: 404 }); },
	}), /请更新后重试/);
	assert.equal(calls.length, 2);
});

test("outline publication uses the saved baseline without a follow-up read", async () => {
	const base = [{ idx: 0, start_ms: 0, end_ms: 1234, title: " 原章节 " }];
	const op = { type: "save_outline", lecture_id: "lecture", text: "00:00-00:01：新章节", base: JSON.stringify(base) };
	const calls = [];
	const deps = { api: async (...args) => { calls.push(args); return []; } };
	for (const saved of [op, { ...op, base: [] }]) {
		assert.deepEqual(await runOp(saved, deps), { timeline: [], lecture_id: "lecture" });
	}
	assert.deepEqual(calls, [base, []].map((expected) => ["PUT", "/api/lectures/lecture/timeline/confirmed", { text: op.text, base: expected }]));
	await assert.rejects(runOp({ ...op, base: null }, deps), { status: 409 });
	await assert.rejects(runOp(op, {
		api: async () => { throw Object.assign(new Error("route missing"), { status: 404 }); },
	}), /请更新后重试/);
	assert.equal(calls.length, 2);
});

test("LMS notes are visible and edits and undo carry a checked baseline",async()=>{
 const old=globalThis.fetch;
 const id="lms:demo/main:work";
 const row={id,source:"lms",title:"Essay",local_note:"read",due_date:"2026-12-22"};
 globalThis.fetch=async url=>Response.json(String(url).includes("?")?[row]:row);
 try{
  const tools=createTools({}, {}, {act:async p=>p});
  const list=tools.find(t=>t.name==="list_schedule");
  assert.match(JSON.stringify(await list.execute("1",{})),/local_note: read/);
  const edit=tools.find(t=>t.name==="update_schedule");
  assert.ok(edit.parameters.properties.local_note);
  await assert.rejects(edit.execute("2",{id,local_note:"memo",done:true}));
  const proposal=await edit.execute("3",{id,local_note:"memo"});
  assert.equal(proposal.forceConfirm,true);
  for(const [op,before,after] of [[proposal.op,"read","memo"],[proposal.undo,"memo","read"]]){
   await runOp(op,{api:async (...args)=>assert.deepEqual(args,["PATCH","/api/lms/items/"+encodeURIComponent(id),{local_note:after,base:{local_note:before}}])});
  }
 }finally{globalThis.fetch=old;}
});

import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { once } from "node:events";
import { createServer } from "node:http";
import { createInterface } from "node:readline";
import test from "node:test";
import { fileURLToPath } from "node:url";

const entry = fileURLToPath(new URL("./desk-mcp.mjs", import.meta.url));
const ping = JSON.stringify({ jsonrpc: "2.0", id: 1, method: "ping" }) + "\n";

async function start(t, url = "http://127.0.0.1:1") {
	const child = spawn(process.execPath, [entry], {
		env: { ...process.env, COURSIVE_DESK_URL: url, COURSIVE_DESK_KEY: "synthetic" },
	});
	t.after(() => child.kill());
	child.stderr.setEncoding("utf8");
	let diagnostic = "";
	child.stderr.on("data", chunk => { diagnostic += chunk; });
	const done = once(child, "close");
	child.stdin.write(ping);
	const [line] = await once(createInterface({ input: child.stdout }), "line");
	assert.deepEqual(JSON.parse(line).result, {});
	return { child, done: async () => assert.deepEqual(await done, [0, null], diagnostic) };
}

test("EOF aborts a live tool fetch and releases the MCP process", { timeout: 10000 }, async t => {
	const server = createServer();
	server.listen(0, "127.0.0.1");
	await once(server, "listening");
	t.after(() => { server.closeAllConnections(); server.close(); });
	const { child, done } = await start(t, "http://127.0.0.1:" + server.address().port);
	const incoming = once(server, "request");
	child.stdin.write(JSON.stringify({ jsonrpc: "2.0", id: 2, method: "tools/call",
		params: { name: "canvas_map", arguments: {} } }) + "\n");
	const [request, response] = await incoming;
	request.resume();
	const released = once(response, "close");
	child.stdin.end();
	await Promise.all([done(), released]);
});

test("a disconnected stdout closes the bridge quietly even if stdin is still open", { timeout: 10000 }, async t => {
	const { child, done } = await start(t);
	child.stdout.destroy();
	child.stdin.write(ping);
	await done();
});

test("a departed parent does not strand a bridge on inherited pipes", {
	timeout: 15000, skip: process.platform === "win32",
}, async t => {
	// Keep both ends open after the intermediary exits. The child's stdout EOF
	// proves that it left without depending on the client's stdin EOF.
	const parent = spawn(process.execPath, ["-e", `
		const child = require("node:child_process").spawn(process.execPath, [process.argv[1]], { stdio: [4, 1, 2] });
		process.send(child.pid);
		process.on("message", () => process.exit(0));
	`, entry], { stdio: ["ignore", "pipe", "pipe", "ipc", "pipe"] });
	t.after(() => parent.kill());
	const [pid] = await once(parent, "message");
	const output = createInterface({ input: parent.stdout });
	let ended = false;
	output.once("close", () => { ended = true; });
	t.after(() => {
		if (!ended) {
			try { process.kill(pid); } catch (error) { if (error.code !== "ESRCH") throw error; }
		}
	});
	parent.stdio[4].write(ping);
	const [line] = await once(output, "line");
	assert.deepEqual(JSON.parse(line).result, {});
	const done = once(output, "close");
	parent.send("exit");
	await done;
});

test("replace a running registry and validator without replacing stdio", {timeout:15000}, async t=>{
 const {cp,mkdtemp,rm,appendFile}=await import("node:fs/promises");
 const {tmpdir}=await import("node:os");
 const {join,dirname}=await import("node:path");
 const dir=await mkdtemp(join(tmpdir(),"desk-live-"));
 t.after(()=>rm(dir,{recursive:true,force:true}));
 for(const f of ["desk-mcp.mjs","desk-modules.mjs","desk-guidance.mjs","desk-tools.mjs","desk-app.mjs","desk-connection.mjs","tool-registry"])
  await cp(join(dirname(entry),f),join(dir,f),{recursive:true});
 const child=spawn(process.execPath,[join(dir,"desk-mcp.mjs")],{env:{...process.env,COURSIVE_DESK_URL:"http://127.0.0.1:1",COURSIVE_DESK_KEY:"fixture"}});
 t.after(()=>child.kill());
 const lines=createInterface({input:child.stdout})[Symbol.asyncIterator]();
 const read=async()=>JSON.parse((await lines.next()).value);
 const send=(id,method,params)=>child.stdin.write(JSON.stringify({jsonrpc:"2.0",id,method,params})+"\n");
 send(1,"initialize");
 assert.equal((await read()).result.capabilities.tools.listChanged,true);
 await appendFile(join(dir,"tool-registry/scoped.mjs"),'\ndeskTools.push({name:"fresh",inputSchema:{type:"object",properties:{added:{type:"string"}},required:["added"]}});\n');
 await appendFile(join(dir,"desk-guidance.mjs"),'\nvalidateArguments = () => {throw Error("new validator")};\n');
 assert.equal((await read()).method,"notifications/tools/list_changed");
 send(2,"tools/list");
 assert.equal((await read()).result.tools.find(t=>t.name==="fresh").inputSchema.properties.added.type,"string");
 send(3,"tools/call",{name:"fresh",arguments:{added:"ok"}});
 assert.equal((await read()).result.content[0].text,"new validator");
 child.stdin.end();
});

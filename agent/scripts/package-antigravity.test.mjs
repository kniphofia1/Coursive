import { spawn, execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createInterface } from "node:readline";
import assert from "node:assert/strict";
import test from "node:test";
import { proposedTools } from "./fixtures/anchor-contract.mjs";
import { toolFailure, validateArguments } from "../src/desk-guidance.mjs";

test("portable stdio initializes offline and recovers from invalid input and cancellation", {timeout:20000}, async t=>{
 const home=await mkdtemp(join(tmpdir(),"coursive-plugin-"));
 t.after(()=>rm(home,{recursive:true,force:true}));
 const root=join(home,"plugin");
 execFileSync(process.execPath, [fileURLToPath(new URL("./package-antigravity.mjs", import.meta.url)),root]);
 const read=path=>readFile(join(root,path),"utf8");
 const config=JSON.parse(await read("mcp_config.json")).mcpServers.desk;
 assert.equal(config.command,"node");
 assert.ok((await read("rules/AGENTS.md")).trim().split("\n").length<=10);
 for(const name of ["coursive-canvas","coursive-4layer-review"]){
  assert.ok((await read("skills/"+name+"/SKILL.md")).startsWith("---\nname: "+name+"\n"));
 }
 const script=config.args[0].replace("$"+"{PLUGIN_ROOT}",root);
 const proc=spawn(process.execPath,[script],{cwd:home,env:{HOME:home,USERPROFILE:home,XDG_DATA_HOME:home,SystemRoot:process.env.SystemRoot}});
 t.after(()=>proc.kill());
 const lines=createInterface({input:proc.stdout})[Symbol.asyncIterator]();
 let id=0;
 const send=data=>proc.stdin.write(JSON.stringify({jsonrpc:"2.0",...data})+"\n");
 async function request(method,params,cancel=false){
  send({id:++id,method,params});
  if(cancel)send({method:"notifications/cancelled",params:{requestId:id}});
  const msg=JSON.parse((await lines.next()).value);
  assert.equal(msg.id,id);
  return msg.result;
 }
 const hello=await request("initialize",{protocolVersion:"2025-06-18"});
 assert.match(hello.instructions,/read_material_page/);
 assert.doesNotMatch(hello.instructions,/link_anchor|upsert_term_card|bind_canvas_course|request_lecture_transcribe|read_material_pages_batch/);
 const {tools}=await request("tools/list");
 const frozen=JSON.parse(await readFile(new URL("../src/tool-registry/public.snapshot.json",import.meta.url)));
 assert.deepEqual(tools,frozen.app);
 assert.equal(tools.length,34);
 for(const name of ["read_material_pages_batch","bind_canvas_course","request_lecture_transcribe"]){
  assert.equal((await request("tools/call",{name,arguments:{}})).isError,true);
 }
 const bad=await request("tools/call",{name:"locate",arguments:{card:12,page:0,region:[0,0,1,1.2]}});
 assert.deepEqual(bad.structuredContent.missing_fields,["revision"]);
 assert.deepEqual(bad.structuredContent.invalid_fields,["card","page","region"]);
 const offline=await request("tools/call",{name:"list_canvases",arguments:{}},true);
 assert.equal(offline.isError,true);
 assert.deepEqual(await request("ping"),{});
 assert.equal((await request("tools/call",{name:"get_canvas",arguments:{}})).isError,true);
 const denied=toolFailure({status:403,message:"denied"},"front");
 assert.equal(denied.next_action,"open_canvas");
 assert.equal(denied.foreground_canvas,"front");
 proc.stdin.end();
});

test("draft anchor contract stays separate from the public registry",()=>{
 const tools=proposedTools();
 assert.equal(tools.length,37);
 const schema=name=>tools.find(tool=>tool.name===name).inputSchema;
 assert.throws(()=>validateArguments(schema("bind_canvas_course"),{course_id:12}),error=>{
  assert.deepEqual(error.missing,["canvas_id"]);
  assert.deepEqual(error.invalid,["course_id"]);
  return true;
 });
 assert.equal(schema("request_lecture_transcribe").properties.keep_video.const,false);
 assert.equal(schema("read_material_pages_batch").properties.pages.maxItems,8);
 const op=schema("propose").properties.operations.items.properties;
 assert.ok(op.op.enum.includes("link_anchor") && op.op.enum.includes("upsert_term_card"));
 for(const endpoint of [op.source,op.target]){
  assert.equal(endpoint.properties.page.minimum,1);
  assert.deepEqual(endpoint.properties.region.items,{type:"number",minimum:0,maximum:1});
 }
 assert.equal(schema("create_quiz").properties.questions.items.anyOf.length,2);
});

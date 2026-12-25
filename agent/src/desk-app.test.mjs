import assert from "node:assert/strict";
import {mkdtemp,rm,writeFile} from "node:fs/promises";
import {createServer} from "node:http";
import {tmpdir} from "node:os";
import {join} from "node:path";
import test from "node:test";
import {appDeskClient,appTools} from "./desk-app.mjs";
import {deskTools,literalOrigin} from "./desk-tools.mjs";

test("app and view grants stay private, status polling is read-only", async t=>{
 const dir=await mkdtemp(join(tmpdir(),"coursive-app-test-"));
 t.after(()=>rm(dir,{recursive:true,force:true}));
 const seen=[];
 const srv=createServer((req,res)=>{
  seen.push([req.url,req.headers.authorization]);
  const data=req.url.endsWith("/attach")?{key:"catalog-grant",expires_at:Date.now()/1000+60}:
   req.url.endsWith("/get_action_status")?{state:"accepted",receipt:{base:"base"},binding:{canvas_id:"nb:fixture",key:"view-grant"}}:
   req.url.endsWith("/create_canvas")?{request_id:"r",state:"pending"}:{text:"passage"};
  res.setHeader("content-type","application/json");res.end(JSON.stringify(data));
 });
 await new Promise(r=>srv.listen(0,"127.0.0.1",r));t.after(()=>new Promise(r=>srv.close(r)));
 const url="http://127.0.0.1:"+srv.address().port;
 await writeFile(join(dir,"app-desk.json"),JSON.stringify({url,pair:"pair-only"}));
 const call=appDeskClient(dir);
 const created=await call("create_canvas",{title:"Example"});
 assert.equal(JSON.parse(created[0].text).state,"accepted");
 assert.equal(JSON.parse(created[0].text).binding.key,undefined);
 const returned=await call("get_action_status",{request_id:"r"});
 assert.deepEqual(JSON.parse(returned[0].text).binding,{canvas_id:"nb:fixture",base:"base"});
 await call("read_material_passage",{canvas_id:"nb:fixture",path:"a.md"});
 assert.deepEqual(seen.map(x=>x[1]),["Bearer pair-only","Bearer catalog-grant","Bearer catalog-grant","Bearer catalog-grant","Bearer view-grant"]);
 await call("list_schedule",{});
 assert.deepEqual(seen.at(-1),["/desk/app/tool/list_schedule","Bearer view-grant"]);
 assert.deepEqual(deskTools.map(t=>t.name),["canvas_map","source_slice","locate","propose"]);
 assert.ok(appTools.some(t=>t.name==="get_action_status"));
});

test("discovery requires literal loopback and refuses redirects before sending a grant elsewhere",async t=>{
 for(const address of ["http://localhost:1","http://127.1:1","http://127.0.0.1:1/path","https://127.0.0.1","http://user@127.0.0.1"])
  assert.throws(()=>literalOrigin(address));
 assert.equal(literalOrigin("http://[::1]:123"),"http://[::1]:123");
 let redirected=false;
 const s=createServer((req,res)=>{if(req.url==="/other")redirected=true;res.writeHead(302,{location:"/other"});res.end()});
 await new Promise(r=>s.listen(0,"127.0.0.1",r));t.after(()=>new Promise(r=>s.close(r)));
 const dir=await mkdtemp(join(tmpdir(),"coursive-redirect-"));t.after(()=>rm(dir,{recursive:true,force:true}));
 await writeFile(join(dir,"app-desk.json"),JSON.stringify({url:"http://127.0.0.1:"+s.address().port,pair:"fixture"}));
 await assert.rejects(appDeskClient(dir)("list_courses",{}));assert.equal(redirected,false);
});

test("external preparation stages work and never exposes an owner consent action",async()=>{
 const call=appDeskClient();
 for (const name of ["consent","accept","upload"]) await assert.rejects(call(name,{}),/未知/);
 const schema=appTools.find(t=>t.name==="request_material_prepare").inputSchema;
 assert.deepEqual(schema.properties.action.enum,["asr_clip","asr_full","mineru"]);
 assert.equal(schema.additionalProperties,false);
 assert.equal(schema.properties.challenge,undefined);
});

test("workspace activity slides the paired client session and a new focus needs approval", async t=>{
 const dir=await mkdtemp(join(tmpdir(),"coursive-idle-"));
 t.after(()=>rm(dir,{recursive:true,force:true}));
 let now=Date.now(), attaches=0, openedWith, maps=0;
 t.mock.method(Date,"now",()=>now);
 const srv=createServer((req,res)=>{
  let result={};
  const key=req.headers.authorization;
  if(req.url==="/desk/app/attach"){
   attaches++;
   result={key:"catalog",expires_at:Math.floor(now/1000)+1800};
  }else if(req.url==="/desk/app/tool/create_canvas" || req.url==="/desk/app/tool/open_canvas"){
   openedWith=key;
   result={state:"accepted",binding:{canvas_id:"nb:fixture",key:"scoped",expires_at:Math.floor(now/1000)+1800}};
  }else if(req.url==="/desk/tool/canvas_map"){
   assert.equal(key,"Bearer scoped");
   maps++;
   res.setHeader("X-Coursive-Session-Expires",String(Math.floor(now/1000)+1800));
  }else if(req.url==="/desk/app/tool/list_folder"){
   assert.equal(key,"Bearer scoped");
   res.setHeader("X-Coursive-Session-Expires",String(Math.floor(now/1000)+1800));
  }else{res.writeHead(404);}
  res.end(JSON.stringify(result));
 });
 await new Promise(r=>srv.listen(0,"127.0.0.1",r));
 t.after(()=>new Promise(r=>srv.close(r)));
 const url="http://127.0.0.1:"+srv.address().port;
 const focus=pair=>writeFile(join(dir,"active-desk.json"),JSON.stringify({url,pair}));
 await writeFile(join(dir,"app-desk.json"),JSON.stringify({url,pair:"pair"}));
 await focus("first");
 const call=appDeskClient(dir);
 await assert.rejects(call("canvas_map",{}),/确认/);
 await call("create_canvas",{title:"Example"});
 now+=20*60_000;
 await call("canvas_map",{});
 now+=20*60_000;
 await call("list_folder",{});
 now+=20*60_000;
 await call("canvas_map",{});
 assert.equal(attaches,1);
 await focus("second");
 await assert.rejects(call("canvas_map",{}),/确认/);
 assert.equal(maps,2);
 await call("open_canvas",{canvas_id:"nb:fixture"});
 assert.equal(openedWith,"Bearer catalog");
 now+=31*60_000;
 await assert.rejects(call("canvas_map",{}),/确认/);
 assert.equal(attaches,2);
});

test("paired client binds to successive foreground views only when the daemon allows it", async t=>{
 const dir=await mkdtemp(join(tmpdir(),"coursive-follow-"));
 t.after(()=>rm(dir,{recursive:true,force:true}));
 let foreground="first", allow=true;
 const calls=[];
 const srv=createServer(async (req,res)=>{
  let raw=""; for await(const chunk of req)raw+=chunk;
  const body=JSON.parse(raw);
  let result={};
  if(req.url==="/desk/app/attach")result={key:"catalog",expires_at:Date.now()/1000+1800,trust_policy_supported:true};
  else if(req.url==="/desk/app/bind"){
   assert.equal(req.headers.authorization,"Bearer catalog");
   assert.equal(body.pair,foreground);
   if(allow)result={key:"scope-"+foreground,canvas_id:"nb:"+foreground,expires_at:Date.now()/1000+1800};
   else {res.statusCode=403; result={error:"请先确认打开目标画布"};}
  }else{
   assert.equal(req.headers.authorization,"Bearer scope-"+foreground);
   calls.push([foreground,req.url]);
   if(req.url.endsWith("/propose"))result={state:"pending"};
  }
  res.end(JSON.stringify(result));
 });
 await new Promise(r=>srv.listen(0,"127.0.0.1",r));
 t.after(()=>new Promise(r=>srv.close(r)));
 const url="http://127.0.0.1:"+srv.address().port;
 await writeFile(join(dir,"app-desk.json"),JSON.stringify({url,pair:"paired"}));
 const focus=()=>writeFile(join(dir,"active-desk.json"),JSON.stringify({url,pair:foreground}));
 const call=appDeskClient(dir);
 await focus(); await call("canvas_map",{});
 foreground="second";await focus();await call("propose",{});
 allow=false;foreground="third";await focus();
 await assert.rejects(call("canvas_map",{}),/确认/);
 assert.deepEqual(calls,[["first","/desk/tool/canvas_map"],["second","/desk/tool/propose"]]);
});

test("a targeted page read returns the PNG and its proof without navigating",async t=>{
 const dir=await mkdtemp(join(tmpdir(),"coursive-headless-"));
 t.after(()=>rm(dir,{recursive:true,force:true}));
 const requests=[];
 const srv=createServer(async(req,res)=>{
  let data="";
  for await(const part of req)data+=part;
  requests.push({path:req.url,body:JSON.parse(data)});
  const result=req.url.endsWith("/attach")?{key:"session",expires_at:Date.now()/1000+60,target_canvas_supported:true}:{mimeType:"image/png",data:"iVBORw0KGgo=",source_token:"read-page",page:2};
  res.setHeader("content-type","application/json");res.end(JSON.stringify(result));
 });
 await new Promise(ok=>srv.listen(0,"127.0.0.1",ok));
 t.after(()=>new Promise(ok=>srv.close(ok)));
 await writeFile(join(dir,"app-desk.json"),JSON.stringify({url:"http://127.0.0.1:"+srv.address().port,pair:"discovery"}));
 const args={canvas_id:"nb:test",path:"slides.pdf",page:2,include_image:true};
 const result=await appDeskClient(dir)("read_material_page",args);
 assert.deepEqual(requests.map(r=>r.path),["/desk/app/attach","/desk/app/tool/read_material_page"]);
 assert.deepEqual(requests[1].body,args);
 assert.deepEqual(JSON.parse(result[0].text),{source_token:"read-page",page:2});
 assert.equal(result[1].type,"image");assert.equal(result[1].mimeType,"image/png");
});

test("expired leases discard bindings and a 401 only polls the original receipt",async t=>{
 const dir=await mkdtemp(join(tmpdir(),"coursive-stale-"));t.after(()=>rm(dir,{recursive:true,force:true}));
 const writes=[];let polls=0;
 const srv=createServer(async(req,res)=>{
  let body="";for await(const b of req)body+=b;
  const input=JSON.parse(body);
  let result={};
  if(req.url.endsWith("/attach")) result={key:"session",expires_at:Date.now()/1000+60,target_canvas_supported:true};
  if(req.url.endsWith("/open_canvas"))result={state:"accepted",binding:{canvas_id:"original",key:"bound"}};
  if(req.url.endsWith("/canvas_map")){
   assert.equal(req.headers.authorization,"Bearer bound");
   res.setHeader("X-Coursive-Lease-Status","expired");
  }
  if(req.url.endsWith("/propose")){
   writes.push([input,req.headers.authorization]);res.statusCode=401;
  }
  if(req.url.endsWith("/get_action_status")){
   polls++;assert.match(input.request_id,/^receipt-/);res.statusCode=404;
  }
  res.end(JSON.stringify(result));
 });
 await new Promise(r=>srv.listen(0,"127.0.0.1",r));t.after(()=>new Promise(r=>srv.close(r)));
 await writeFile(join(dir,"app-desk.json"),JSON.stringify({url:"http://127.0.0.1:"+srv.address().port,pair:"fixture"}));
 const call=appDeskClient(dir);
 await call("open_canvas",{canvas_id:"original"});
 await call("canvas_map",{});
 await assert.rejects(call("propose",{}),/过期/);
 await assert.rejects(call("propose",{canvas_id:"original"}),{status:401});
 assert.equal(writes.length,1);assert.equal(writes[0][1],"Bearer session");
 assert.ok(writes[0][0].request_id);assert.equal(writes[0][0].canvas_id,"original");assert.equal(polls,1);
});

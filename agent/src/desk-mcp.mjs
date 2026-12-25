import {watchRegistry} from "./desk-modules.mjs";
// Local stdio MCP transport. The process never receives the application's owner token.
import { readFile } from "node:fs/promises";
import { createInterface } from "node:readline";
const parent = process.ppid;
const grant = process.argv[2] ? JSON.parse(await readFile(process.argv[2], "utf8")) :
  {url:process.env.COURSIVE_DESK_URL, key:process.env.COURSIVE_DESK_KEY};
const running = new Map();
let closed = false;
const send = response => !closed && process.stdout.write(JSON.stringify({jsonrpc:"2.0",...response})+"\n");
const versions = ["2025-11-25","2025-06-18","2025-03-26","2024-11-05"];
let initialized=false;
const modules=await watchRegistry(grant,()=>{
 if(initialized)send({method:"notifications/tools/list_changed"});
});
async function dispatch(req){
 const {registry,client,validateArguments,instructions,toolFailure}=modules.read();
 if(req.jsonrpc!=="2.0" || typeof req.method!=="string")return;
 if(req.method==="notifications/cancelled"){running.get(req.params?.requestId)?.abort();return;}
 if(req.id==null)return;
 const reply = result=>send({id:req.id,result});
 switch(req.method){
 case "initialize":initialized=true;return reply({protocolVersion:versions.includes(req.params?.protocolVersion)?req.params.protocolVersion:versions[0],capabilities:{tools:{listChanged:true}},instructions:instructions(!!grant.key),serverInfo:{name:"coursive",version:"2.0"}});
 case "ping":return reply({});
 case "tools/list":return reply({tools:registry.list()});
 case "tools/call":{
  if(running.has(req.id))return send({id:req.id,error:{code:-32600,message:"Duplicate request id"}});
  const ac=new AbortController();running.set(req.id,ac);
  try{
   validateArguments(registry.require(req.params?.name).tool.inputSchema,req.params?.arguments??{});
   return reply({content:await registry.execute(req.params?.name,req.params?.arguments??{},ac.signal)});}
  catch(e){return reply({isError:true,structuredContent:toolFailure(e,client.foreground?.()),content:[{type:"text",text:e.message}]});}
  finally{running.delete(req.id);}
 }
 default:return send({id:req.id,error:{code:-32601,message:"Method not found"}});
 }
}
const input=createInterface({input:process.stdin,crlfDelay:Infinity});
input.on("line",line=>{
 if(line.length>1024*1024)return send({id:null,error:{code:-32600,message:"Request too large"}});
 try{void dispatch(JSON.parse(line)).catch(()=>send({id:null,error:{code:-32603,message:"Request failed"}}));}
 catch{send({id:null,error:{code:-32700,message:"Invalid JSON"}});}
});
// The launcher may have handed these pipes to another process. EOF alone
// cannot detect that the client which owns our session has gone away.
const parentWatch = setInterval(() => {
 if(process.ppid !== parent) return shutdown();
 if(process.platform === "win32"){
  // Windows keeps the original parent id even after its process exits.
  try { process.kill(parent, 0); }
  catch(error){ if(error.code === "ESRCH") shutdown(); }
 }
}, 1000);
parentWatch.unref();

function shutdown(){
 if(closed) return;
 closed = true;
 clearInterval(parentWatch);
 modules.close();
 for(const controller of running.values())controller.abort();
 running.clear();
 input.close();
 process.stdin.destroy();
 // Flush any completed replies but never wait indefinitely for a pipe reader.
 if(process.stdout.destroyed || !process.stdout.writableLength) process.exit(0);
 setTimeout(() => process.exit(0), 250).unref();
 process.stdout.write("", () => process.exit(0));
}
input.on("close", shutdown);
input.on("error", shutdown);
process.stdin.on("close", shutdown);
process.stdout.on("error", shutdown);
process.stdout.on("close", shutdown);
for(const signal of ["SIGTERM", "SIGINT", "SIGHUP"])process.on(signal, shutdown);

import {randomUUID,createHash} from "node:crypto";
import {policy} from "./tool-registry/index.mjs";
import {setTimeout as delay} from "node:timers/promises";
import {readFile} from "node:fs/promises";
import {homedir} from "node:os";
import {join} from "node:path";
import {deskClient, deskTools, literalOrigin} from "./desk-tools.mjs";
import {activeDeskClient} from "./desk-connection.mjs";

import {appTools} from "./tool-registry/app.mjs";
export {appTools};
export function appDeskClient(directory=join(process.env.XDG_DATA_HOME||join(homedir(),".local","share"),"coursive")){
 let current,queue=Promise.resolve();
 const legacy=activeDeskClient(join(directory,"active-desk.json"));
 function updateLease(value,status){
  if(status==="expired" && current){
   current.binding=undefined;
   current.pin=undefined;
   current.expired=true;
   return;
  }
  const expires=Number(value);
  if(current && Number.isSafeInteger(expires) && expires>0)current.expires_at=Math.max(current.expires_at,expires);
 }
 function useBinding(binding){
  current.binding=binding;current.expired=false;current.pin=undefined;
  current.submitted=false;
  current.focusPair=undefined;
  updateLease(binding.expires_at);
 }
 async function post(origin,path,key,args,signal,pin){
  const response=await fetch(origin+path,{method:"POST",redirect:"error",signal,
   headers:{...(pin?{"X-Coursive-Target":pin}:{}),Authorization:"Bearer "+key,"Content-Type":"application/json"},body:JSON.stringify(args)});
  const lease=response.headers.get("x-coursive-lease-status");
  updateLease(response.headers.get("x-coursive-session-expires"),lease);
  if(current && lease!=="expired" && response.ok && response.headers.has("x-coursive-target")){
   current.pin=response.headers.get("x-coursive-target");
   current.canvas=Buffer.from(response.headers.get("x-coursive-canvas")||"","hex").toString();
   current.expired=false;
  }
  const result=await response.json();
  if(!response.ok)throw Object.assign(Error(result.error||"本机操作失败"),{status:response.status});

  return result;
 }
 async function invoke(name,args,signal){
  if(name==="propose" && Array.isArray(args.operations)){
   for(const op of args.operations){
    if((op?.op==="add_widget_card" || op?.op==="update" && ["html","svg"].includes(op.format) && op.text!==undefined) && (!["html","svg"].includes(op.format) || typeof op.text!=="string" || !op.text.trim() || Buffer.byteLength(op.text)>256*1024)){
     throw Error("图卡需要 HTML 或 SVG 源码，最多 256 KiB");
    }
   }
  }
  const old=deskTools.some(t=>t.name===name);
  if(!old&&!appTools.some(t=>t.name===name))throw Error("未知的本机工具");
  let descriptor;
  try{descriptor=JSON.parse(await readFile(join(directory,"app-desk.json"),"utf8"));}
  catch(e){if(e.code==="ENOENT"&&old&&!current)return legacy(name,args,signal);throw Error("请先启动 Coursive");}
  const origin=literalOrigin(descriptor.url);
  if(typeof descriptor.pair!=="string"||!descriptor.pair)throw Error("缺少本机发现授权");
  async function attachCatalog(){
   const lease=await post(origin,"/desk/app/attach",descriptor.pair,{},signal);
   current={...lease,pair:descriptor.pair,origin};
  }
  if(!current||current.pair!==descriptor.pair||current.origin!==origin||current.expires_at*1000<=Date.now())await attachCatalog();
  const rule=policy[name];
  if(rule.receipt)args={...args,request_id:args.request_id||randomUUID()};
  async function request(key){
   const explicit=rule.targeted && (args.canvas_id||current.binding?.canvas_id);
   const byCourse=args.course_id||args.lecture_id;
   if(rule.receipt && rule.targeted && current.expired && !args.canvas_id)throw Error("授权已过期，请先重新读取画布");
   if(rule.receipt && rule.targeted && !byCourse && current.target_canvas_supported &&
       (!current.pin || (explicit && explicit!==current.canvas))){
    await post(origin,"/desk/app/tool/get_canvas",key,explicit?{canvas_id:explicit}:{},signal);
    if(current.expired && !explicit)throw Error("请重新确认目标画布");
   }
   const canvas=rule.targeted?(explicit||(!byCourse && current.canvas)||""):"";
   const pin=rule.targeted && canvas===current.canvas?current.pin:undefined;
   if(rule.receipt && rule.targeted && canvas && !args.course_id && !args.lecture_id)args={...args,canvas_id:canvas};
   try{return await post(origin,"/desk/app/tool/"+name,key,args,signal,rule.receipt?pin:undefined);}
   catch(error){
    if(error.status!==401)throw error;
    current.binding=undefined;
    current.expired=true;
    if(!rule.receipt)throw error;
    const id="receipt-"+createHash("sha256").update([name,canvas,args.request_id].join("|")).digest("hex").slice(0,48);
    try{
     if(key===current.key)await attachCatalog();
     const receipt=await post(origin,"/desk/app/tool/get_action_status",current.key,{request_id:id},signal,pin);
     if(receipt.receipt_id===id && receipt.state==="accepted")return receipt;
    }catch{ /* An unknown outcome never authorizes a second write. */ }
    throw Object.assign(error,{request_id:args.request_id});
   }
  }
  if(current.target_canvas_supported && rule.targeted && !args.image){
   const key=!current.headless_full && current.binding && (!args.canvas_id || args.canvas_id===current.binding.canvas_id) ? current.binding.key : current.key;
   const result=await request(key);
   if(result?.mimeType==="image/png" && typeof result.data==="string"){
    const {data,mimeType,...metadata}=result;
    return [{type:"text",text:JSON.stringify(metadata)},{type:"image",mimeType,data}];
   }
   return [{type:"text",text:JSON.stringify(result)}];
  }
  const workspaceTool=["search_library","read_transcript","read_material_passage","list_folder","import_materials","organize_folder","request_material_prepare","list_schedule"].includes(name);
  if((current.binding || current.trust_policy_supported) && (workspaceTool||old||name==="open_canvas")){
   let focus;
   try{focus=JSON.parse(await readFile(join(directory,"active-desk.json"),"utf8"));}catch(e){if(e.code!=="ENOENT")throw e;}
   if(focus){
    if(literalOrigin(focus.url)!==origin)throw Error("画布与本机连接不匹配");
    if(current.focusPair && current.focusPair!==focus.pair)current.binding=undefined;
    const needsBinding=!current.binding && current.trust_policy_supported && (workspaceTool||old);
    if(needsBinding || (current.binding && current.submitted && name==="canvas_map" && !args.offset)){
     const bind=()=>post(origin,"/desk/app/bind",current.key,{pair:focus.pair},signal);
     try{useBinding(await bind());}
     catch(error){
      if(error.status!==401)throw error;
      await attachCatalog();
      useBinding(await bind());
     }
    }
    current.focusPair=focus.pair;
   }
  }
  if(old){
   if(!current.binding)throw Object.assign(Error("请先在前台确认打开目标画布"),{status:403});
   const result=await deskClient(origin,current.binding.key,updateLease)(name,args,signal);
   if(name==="propose")current.submitted=true;
   return result;
  }
  const sameCanvas=name==="open_canvas" && current.binding?.canvas_id===args.canvas_id;
  const key=workspaceTool||sameCanvas?current.binding?.key:current.key;
  if(!key)throw Object.assign(Error("请先在前台确认打开目标画布"),{status:403});
  let result=await request(key);
  if ((name==="open_canvas" || name==="create_canvas") && result.state==="pending") {
   current.binding=undefined;
   for(let i=0;i<10 && result.state==="pending";i++){
    await delay(100,undefined,{signal});
    result=await post(origin,"/desk/app/tool/get_action_status",current.key,{request_id:result.request_id},signal);
   }
  }
  if(result.binding){
   useBinding(result.binding);
   result.binding={canvas_id:result.binding.canvas_id,base:result.receipt?.base};
  }
  return [{type:"text",text:JSON.stringify(result)}];
 }
 const execute=(name,args,signal)=>{
  const pending=queue.then(()=>invoke(name,args,signal)).catch(error=>{
   // Discard a revoked handle. Never replay a failed write automatically.
   if(error.status===401)current=undefined;
   throw error;
  });
  // Return the rejecting promise to the caller and let the next request proceed.
  queue=pending.catch(()=>{});return pending;
 };
 execute.foreground=()=>current && !current.expired && current.expires_at*1000>Date.now()?current.binding?.canvas_id??null:null;
 return execute;
}

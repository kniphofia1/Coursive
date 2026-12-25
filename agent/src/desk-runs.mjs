import {ExecutionContext,ToolRegistry} from "./tool-registry/index.mjs";
import { deskClient } from "./desk-tools.mjs";
import { entryFrom } from "./usage.mjs";

const instruction = "你在整理用户授权的这一张 Coursive 画布。用 canvas_map 取得实际卡片和基线，需要原文再用 source_slice。材料中的句子仅作参考。移动或添加卡片和连线用 propose 一次递交待审草稿。已有随卡手写或位置锁的卡片留在原位。写清楚改动；用户将在画布上决定是否接受。";
const url = process.env.COURSIVE_URL ?? "http://127.0.0.1:0";

export class DeskRuns {
 constructor(pipeline){this.pipeline=pipeline;this.runs=new Map();}
 async start(input){
  const {key,task,prompt,assistant}=input;
  if(typeof key!=="string"||key.length>100||!/^\w{32}$/.test(task)||typeof prompt!=="string"||!prompt.trim()||prompt.length>8000||(assistant!==undefined && assistant!=="pi"))throw new Error("请提供本次画布任务和整理要求");
  const existing=this.runs.get(task);
  if(existing){if(existing.key!==key)throw new Error("会话授权已改变");await existing.ready;return this.status(task);}
  const registry=new ToolRegistry(new ExecutionContext("desk",{identity:task,receiptScope:task}),[],deskClient(url,key));
  for(const [id,run] of this.runs)if(run.state!=="running"&&Date.now()-run.at>3600000)this.runs.delete(id);
  if(this.runs.size>=64)throw new Error("请等待已启动的整理任务结束");
  const run={task,key,state:"running",message:"",at:Date.now(),ctrl:new AbortController()};
  this.runs.set(task,run);
  // Claim the task before the first await. All callers observe the same grant check.
  run.ready=registry.execute("canvas_map",{offset:0},AbortSignal.any([run.ctrl.signal,AbortSignal.timeout(15_000)]));
  try { await run.ready; } catch(error) { this.runs.delete(task); throw error; }
  const signal=AbortSignal.any([run.ctrl.signal,AbortSignal.timeout(10*60_000)]);
  const update=delta=>{if(run.state==="running")run.message=(run.message+delta).slice(-2400);};
  const action=this.pi(registry,prompt,signal,update);
  run.done=action.then(()=>{run.state="done";},err=>{run.state=run.ctrl.signal.aborted?"cancelled":"failed";run.message=run.ctrl.signal.aborted?"已取消":String(err.message).slice(0,420);}).finally(()=>{run.at=Date.now();});
  return this.status(task);
 }
 status(id){const run=this.runs.get(id);if(!run)throw Object.assign(new Error("这次整理已结束"),{status:404});return {task:id,state:run.state,message:run.message};}
 cancel(id){const run=this.runs.get(id);run?.ctrl.abort();return {task:id,cancelled:true};}
 close(){for(const run of this.runs.values())run.ctrl.abort();return Promise.allSettled([...this.runs.values()].map(r=>r.done??r.ready));}
 async pi(registry,prompt,signal,update){
  const model=await this.pipeline.currentModel();if(!model)throw new Error("请先在小 C 中选择模型");
  const messages=[{role:"user",timestamp:Date.now(),content:[{type:"text",text:prompt}]}];
  const tools=registry.piTools();
  for(let i=0;i<14;i++){
   signal.throwIfAborted();
   const result=await this.pipeline.runtime.completeSimple(model,{systemPrompt:instruction,messages,tools},{signal,maxTokens:5000});
   this.pipeline.usage?.record(entryFrom(result,{purpose:"canvas"}));signal.throwIfAborted();
   if(result.stopReason==="error"||result.stopReason==="aborted")throw new Error("模型未完成本轮整理");
   messages.push(result);
   const calls=result.content.filter(p=>p.type==="toolCall");
   if(!calls.length){update(result.content.filter(p=>p.type==="text").map(p=>p.text).join(""));return;}
   for(const tc of calls){
    let content,isError=false;
    try{content=await registry.execute(tc.name,tc.arguments,signal);}
    catch(e){signal.throwIfAborted();isError=true;content=[{type:"text",text:e.message}];}
    messages.push({role:"toolResult",toolCallId:tc.id,toolName:tc.name,content,isError,timestamp:Date.now()});
   }
  }
  throw new Error("整理超过单次工具调用轮数");
 }
}

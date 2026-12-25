import { createHash } from "node:crypto";
import { canvasMemoryPath, courseMemoryPath, sensitiveKind } from "./memory.mjs";
import { compactUiBlocks, matchesCanvasPaste } from "./ui-fabric.mjs";
import { canvasPath } from "./daemon.mjs";

const kinds = ["proposal_accepted","answer_pasted","explicit_correction"];
const labels = {proposal_accepted:"已接受草稿", answer_pasted:"已贴入回答", explicit_correction:"学习者纠偏"};
const clean = value => typeof value === "string" && value.length>0 && value.length<=100 && !/[\\/\x00-\x1f]/u.test(value);
const error = message => Object.assign(new Error(message),{status:400});
const eCanvasKey = (canvas,id) => canvas+"/"+id;
const size = value => Buffer.byteLength(value,"utf8");

export class CanvasSignalLearner {
 constructor({store,enabled,call}){
  this.store=store;this.enabled=enabled;this.call=call;
  this.work=Promise.resolve();this.pending=0;this.outcomes=new Map();
 }
 submit(event){
  if(!event || !kinds.includes(event.kind) || !clean(event.event_id) || !clean(event.source_id) ||
    typeof event.canvas_id!=="string" || !canvasMemoryPath(event.canvas_id) ||
    typeof event.summary!=="string" || size(event.summary)>4096 ||
    (event.kind!=="proposal_accepted" && !clean(event.session_id))) throw error("学习事件无效");
  if (event.scope !== undefined && (event.kind !== "explicit_correction" || !["canvas","course"].includes(event.scope))) throw error("纠偏范围无效");
  if (event.kind === "answer_pasted" && !clean(event.card_id)) throw error("已贴入回答缺少卡片");
  if(sensitiveKind(event.summary))throw error("学习记录含敏感内容");
  const key=createHash("sha256").update(JSON.stringify([event.canvas_id,event.kind,event.source_id])).digest("hex").slice(0,32);
  const outcome=eCanvasKey(event.canvas_id,key);
  if(this.outcomes.get(outcome)==="queued")return {id:key,state:"queued"};
  if(this.pending>=16)return {id:key,state:"budget"};
  this.pending++;
  this.outcomes.set(outcome,"queued");
  const admitted=Date.now();
  this.work=this.work.then(async()=>{
   let state;
   try {state=await this.enabled()?await this.learn(event,key,admitted):"disabled";}
   catch {state="failed";}
   this.outcomes.set(outcome,state);
   if(this.outcomes.size>100)this.outcomes.delete(this.outcomes.keys().next().value);
   this.pending--;
  });
  return {id:key,state:"queued"};
 }
 async learn(e,key,admitted){
  const base=canvasPath(e.canvas_id);
  const map=await this.call("GET",base+"/manifest?max_bytes=1024");
  if(map.canvas_id!==e.canvas_id)throw error("画布归属不符");
  let path=canvasMemoryPath(e.canvas_id),content;
  if(e.kind==="proposal_accepted"){
   const drafts=await this.call("GET",base+"/drafts");
   const draft=(drafts.drafts??drafts).find(d=>d.id===e.source_id && d.decision?.state==="accepted");
   if(!draft || draft.origin==="scheduled")throw error("草稿尚未经确认");
   content=[draft.title,...draft.operations.filter(op=>op.op==="add").map(op=>op.text)].filter(Boolean).join("。");
   path=courseMemoryPath(map.course_id)??path;
  } else {
   const {sessions}=await this.call("GET",base+"/sessions");
   if(!sessions.includes(e.session_id))throw error("会话与画布不符");
   const conv=await this.call("GET",base+"/conversations/"+encodeURIComponent(e.session_id));
   const pin=e.kind==="answer_pasted" ? /#([0-9a-f]{16})$/.exec(e.source_id) : null;
   const source=pin ? e.source_id.slice(0,pin.index) : e.source_id;
   const turn=conv.turns?.find(t=>t.id===source && ["done","applied"].includes(t.state));
   if(!turn)throw error("本轮问题尚未完成");
   if(e.kind==="answer_pasted"){
    const doc=await this.call("GET",base+"/document");
    const card=doc.objects.find(o=>o.id===e.card_id && o.type==="text" && o.document_id===turn.id);
    if(!card || !matchesCanvasPaste(turn,card.text,pin?.[1]))throw error("画布未收到该回答");
    content=card.text;
   }else{
    if(!e.summary.trim() || e.summary.trim()!==turn.question.trim())throw error("只能保存本人确认的纠正原文");
    if(e.scope==="course"){
     path=courseMemoryPath(map.course_id);
     if(!path)throw error("画布未关联课程");
    }
    content=turn.question;
   }
  }
  // Preserve the first complete thought, with a byte ceiling independent of the size of a lecture.
  const sentence=compactUiBlocks(String(content??"")).replace(/\[\[e:[^\]]+\]\]/g,"").replace(/\s+/gu," ").trim().split(/(?<=[。！？.!?])\s*/u)[0];
  if(!sentence||sensitiveKind(content))return "filtered";
  let note="";
  for(const ch of sentence){if(size(note)+size(ch)>512)break;note+=ch;}
  const receipt="<!-- canvas-signal "+key+" ";
  for(let retry=0;retry<3;retry++){
   if(!await this.enabled())return "disabled";
   let previous=null;
   try{previous=await this.store.read(path);}catch(err){if(err.status!==404)throw err;}
   const before=previous?.content??"";
   if(before.includes(receipt))return "duplicate";
   const day=new Date(admitted).toISOString().slice(0,10);
   const used=[...before.matchAll(/<!-- canvas-signal [a-f0-9]{32} (\d{4}-\d{2}-\d{2})(?: (?:proposal_accepted|answer_pasted|explicit_correction))? -->/g)].filter(m=>m[1]===day).length;
   if(used>=8)return "budget";
   const next=(before||"---\ntitle: 学习记忆\ndescription: 已确认的学习记录\n---").trimEnd()+"\n\n- ["+labels[e.kind]+"] "+note+" "+receipt+day+" "+e.kind+" -->\n";
   try{await this.store.write(path,next,previous?.hash,admitted);return "saved";}
   catch(err){if(err.status!==409||retry===2)throw err;}
  }
 }
}

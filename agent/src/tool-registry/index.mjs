import {deskTools} from "./scoped.mjs";
import {appTools} from "./app.mjs";

const publicTools = [...deskTools,...appTools];
const catalog = new Set(["undo_action","list_courses","list_lectures","list_canvases","get_action_status"]);
const review = new Set(["create_course","create_lecture","attach_lecture_materials","create_canvas","open_canvas","request_lecture_download","propose_schedule"]);
const takesTarget = new Set(["search_library","read_transcript","read_material_passage","list_folder","import_materials","organize_folder","request_material_prepare"]);
export const policy = Object.freeze(Object.fromEntries(publicTools.map(({name,inputSchema})=>{
 const capability = name==="locate"?"scoped":catalog.has(name)?"catalogMetadata":review.has(name)?"requestReview":"workspaceContent";
 const targeted = capability==="workspaceContent";
 const receipt = !!inputSchema.properties.task_id;
 return [name,Object.freeze({capability,targeted,receipt,stripTarget:targeted&&!takesTarget.has(name)})];
})));

export class ExecutionContext {
 constructor(surface,{identity="",target={},grant,receiptScope="",evidence}={}){
  this.surface=surface;
  this.identity=identity;
  this.target=Object.freeze({...target});
  this.receiptScope=receiptScope;
  this.grant=grant;
  this.evidence=evidence;
  Object.freeze(this);
 }
}

export class ToolRegistry {
 #entries=new Map();
 constructor(context,definitions=[],adapter){
  this.context=context;
  const surface=context.surface;
  const scoped=["scoped","desk"].includes(surface);
  if(scoped || surface==="app")definitions=scoped?deskTools:publicTools;
  else if(!["pi","drawer"].includes(surface))throw Error("未知的工具范围");
  for(const tool of definitions){
   if(!tool.name || this.#entries.has(tool.name))throw Error("工具名重复或缺失 "+tool.name);
   if(context.grant && !context.grant(tool,context))continue;
   this.#entries.set(tool.name,{tool,execute:adapter ? (...args)=>adapter(tool.name,...args):tool.execute});
  }
 }
 list(){return Array.from(this.#entries.values(),entry=>entry.tool);}
 require(name){
  const entry=this.#entries.get(name);
  if(!entry)throw Error("本轮不可使用此工具");
  return entry;
 }
 async execute(name,...args){
  const entry=this.require(name);
  const target=this.context.target;
  if(target.canvasId && args[0]?.canvas_id && args[0].canvas_id!==target.canvasId)throw Error("目标画布超出本轮授权");
  return entry.execute(...args);
 }
 piTools(){
  return this.list().map(tool=>tool.inputSchema?
   {name:tool.name,description:tool.description,parameters:tool.inputSchema}:
   {...tool,execute:(...args)=>this.execute(tool.name,...args)});
 }
}

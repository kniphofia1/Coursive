// Review fixture for draft-unified-anchors. The shipped registry and portable
// plugin never import this module. Keep the approved definitions immutable.
import {appTools} from "../../src/tool-registry/app.mjs";
import {deskTools} from "../../src/tool-registry/scoped.mjs";
import {coordinates,locator} from "../../src/tool-registry/locator.mjs";

const str={type:"string"}, num={type:"integer",minimum:0};
function tool(name,description,properties,required=[]){
 return {name,description,inputSchema:{type:"object",properties,required,additionalProperties:false}};
}
const write={task_id:str,request_id:str};
const option={type:"object",properties:{text:str,rationale:str},required:["text","rationale"],additionalProperties:false};
const question={type:"object",properties:{kind:{enum:["single_choice","short_answer","flashcard"]},reference_points:{type:"array",items:str,minItems:1,maxItems:12},id:str,stem:str,options:{type:"array",items:option},answer:num,hint:str,topic:str,source_token:str},required:["stem","source_token"],anyOf:[{properties:{kind:{const:"single_choice"}},required:["options","answer"]},{properties:{kind:{enum:["short_answer","flashcard"]}},required:["kind","reference_points"]}],additionalProperties:false};
export function proposedTools() {
 const tools = structuredClone([...deskTools, ...appTools]);
 const toolByName = name => tools.find(t => t.name === name);
 const props = name => toolByName(name).inputSchema.properties;
 tools.push(
 tool("read_material_pages_batch","Read up to eight distinct one-based pages of one original in order. Each page returns its own source_token.",{canvas_id:str,path:str,pages:{type:"array",minItems:1,maxItems:8,uniqueItems:true,items:{type:"integer",minimum:1}}},["path","pages"]),
 tool("bind_canvas_course","Attach one existing course to the authorized notebook. Retain all other courses.",{...write,canvas_id:str,course_id:str},["canvas_id","course_id"]),
 tool("request_lecture_transcribe","Request local ASR. No new video is retained. Poll get_action_status using the request_id.",{...write,lecture_ids:{type:"array",items:str,minItems:1,maxItems:32,uniqueItems:true},keep_video:{type:"boolean",const:false,default:false}},["lecture_ids"]),
 );
 props("create_quiz").questions.items = question;
 toolByName("create_quiz").description = "Create a sourced single choice, short answer or flashcard question.";
 for (const name of ["source_slice","locate"]) Object.assign(props(name),coordinates);
 const operation = props("propose").operations.items.properties;
 operation.op.enum.push("link_anchor","upsert_term_card");
 Object.assign(operation,{source:locator,target:locator,
  relation:{enum:["define","evidence","drill","expand","compare"]},preview:str,scope:str,slug:str});
 return tools;
}

import test from "node:test";
import assert from "node:assert/strict";
import { CanvasRunner } from "./canvas-agent.mjs";
import { drawerRequest } from "./canvas-drawer.mjs";

test("a digest consumes only its topic and never inherits image, proposal or quiz grants", () => {
 const chip = {id:"first",kind:"card",object_id:"source",label:"draft"};
 const parsed = drawerRequest({
  conversation_id:"session", turn_id:"turn", canvas_id:"here", selection:{ revision:2 },
  attachments:[{id:"pending"}],
  drawer:{ canvas_id:"here",session_id:"session",turn_id:"turn",viewport:[0,0,600,400],
    chips:[chip],ambient_focus:chip,intent:"digest",skill:"handout",
    proposal_grant:true,quiz_grant:true,allow_visuals:true,auto_apply:true },
 });
 assert.deepEqual(parsed.attachments, []);
 assert.deepEqual(parsed.selection.objects, []);
 assert.equal(parsed.drawer.skill, undefined);
 for(const flag of ["proposal_grant","quiz_grant","allow_visuals","auto_apply"])assert.equal(parsed.drawer[flag], false);
});


test("a digest loads its saved topic without leaking previous topics, failures or past summaries", async () => {
 const canvas="lec:test";
 const context = {
  canvas_id:canvas, session_id:"drawer-session", turn_id:"turn-6",
  viewport:[0,0,480,640], chips:[], intent:"digest"
 };
 const runner=new CanvasRunner({
  currentModel:async()=>({id:"fixture"}),
  runtime:{completeSimple:async(_model,input)=>{
   const prompt=JSON.stringify(input.messages);
   assert.match(prompt,/question-one/);
   assert.match(prompt,/answer-two/);
   assert.doesNotMatch(prompt,/omitted/);
   assert.ok(!input.tools.some(t=>t.name==="propose"));
   return {role:"assistant",stopReason:"stop",usage:{},content:[{type:"text",text:"summary"}]};
  }}
 },{
  bindSession:async()=>{},drawerMemory:async()=>"",
  call:async(_method,path)=>{
   if(path.includes("/manifest?"))return {canvas_id:canvas,title:"canvas",course_id:"",cards:[],edges:[],files:[],truncated:false};
   if(path.endsWith("/context"))return {revision:2,object_ids:[],sources:[]};
   if(path.endsWith("/conversations/drawer-session"))return {turns:[
    {id:"turn-1",topicId:"1",question:"omitted",answer:"omitted",state:"done"},
    {id:"turn-2",topicId:"2",question:"question-one",answer:"answer-one",state:"done"},
    {id:"turn-3",topicId:"2",question:"omitted",answer:"omitted",state:"error"},
    {id:"turn-4",topicId:"2",question:"question-two",answer:"answer-two",state:"done"},
    {id:"turn-5",topicId:"2",question:"omitted",answer:"omitted",digest:true,state:"done"},
    {id:"turn-6",topicId:"2",question:"digest",digest:true,state:"running"},
   ]};
   assert.fail(path);
  }
 });
 const started=await runner.start({canvas_id:canvas,lecture_id:"test",drawer:context,
  conversation_id:context.session_id,turn_id:context.turn_id,question:"digest",selection:{revision:2}});
 await runner.jobs.get(started.id).done;
 const result=runner.status(started.id);
 assert.equal(result.state,"done",result.error);
 assert.equal(result.answer,"summary");
});

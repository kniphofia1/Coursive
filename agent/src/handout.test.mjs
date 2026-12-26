import assert from "node:assert/strict";
import test from "node:test";
import { drawerRequest } from "./canvas-drawer.mjs";
import { CanvasWorkspace } from "./canvas-workspace.mjs";

test("handout keeps its grant on widget shortcuts and stages a cited mixed batch",async()=>{
 const request=drawerRequest({canvas_id:"c",turn_id:"t",conversation_id:"s",selection:{revision:1},question:"讲义",
  drawer:{skill:"handout",canvas_id:"c",session_id:"s",turn_id:"t",chips:[],viewport:[0,0,800,600],intent:"widget"}});
 const ws=new CanvasWorkspace({manifest:{cards:[]}},request,{id:"view"},{revision:1});
 let proposal;
 ws.call=async(name,args)=>{
  if(name==="list_canvas_cards")return {cards:[],base:"b",layers:[{id:"l"}]};
  proposal=args; return {state:"pending"};
 };
 ws.tokens.set("x","proof");
 const note={op:"add",id:"n",title:"等待时间",text:"## 定义",sources:["proof"]};
 const widget={op:"add_widget_card",id:"w",title:"演示",text:"<b>3</b>",format:"html",sources:["proof"],
  teaching_plan:{bottleneck:"等待",interaction:"拖动",visual_mapping:"数轴",initial_example:"3"}};
 for(const bad of [{...note,text:"+----+----+"},{...widget,sources:[]},{...note,op:"remove"}]){
   await assert.rejects(ws.propose({operations:[bad]}));
   assert.equal(proposal,undefined);
 }
 await ws.propose({title:"讲义",operations:[note,widget,{op:"connect",id:"e",from:"n",to:"w"}]});
 assert.equal(ws.query.get("handout"),"1");
 assert.equal(ws.query.get("widget"),"0");
 assert.equal(proposal.stage_only,true);
 assert.equal(proposal.operations.length,3);
});

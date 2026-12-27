import test from "node:test";
import assert from "node:assert/strict";
import {CanvasRunner} from "./canvas-agent.mjs";
import {parseInkBlocks} from "./ink-beautify.mjs";

const ink = ["a","b"].map((id,i)=>({id,cluster:i,color:12,bounds:[0,0,1,1]}));
const block = {kind:"text",indices:[0],text:"swtch PCB fork() μs",shape:"",uncertainSpans:["PCB"]};
const formula = {...block,kind:"math",indices:[1],text:"-x_i^2 = 3",uncertainSpans:[]};
const json = (...blocks)=>JSON.stringify({blocks});

test("reject invented geometry, duplicates, combined marginalia and guesses",()=>{
  for(const output of ["{}", "invalid",json({...block,indices:[0,1]}),json(block,block),
    json({...block,indices:[2]}), json({...block,uncertainSpans:["switch"]}),json({...block,bounds:[0]})]){
    assert.throws(()=>parseInkBlocks(output,ink));
  }
});

test("one consented visual run sees both images and preserves wrong signs, spelling and uncertainty", async()=>{
 let calls=0;
 const pipeline={currentModel:async()=>({input:["image"],id:"reader",provider:"local"}),
   runtime:{completeSimple:async(_,input)=>{
     calls++;
     assert.equal(input.messages[0].content.filter(c=>c.type==="image").length,2);
     assert.match(input.messages[0].content[0].text,/绝不改错/);
     return {content:[{type:"text",text:json(block,formula)}]};
   }}};
 const runner=new CanvasRunner(pipeline,{call:async(method,path,body)=>{
   assert.equal(method,"POST");
   assert.equal(path,"/api/canvases/board/context");
   assert.equal(body.revision,7);
   return {revision:7,sources:[{kind:"ink",id:"selected-ink",anchor:{stroke_ids:["a","b"]}}]};
 }});
 const request={task:"ink_beautify",lecture_id:"course",canvas_id:"board",question:"整理",keywords:"PCB",ink,
   selection:{revision:7,selection:{stroke_ids:["a","b"]}},allow_images:true,
   visuals:["selected-ink","ink-context"].map(source_id=>({source_id,mime_type:"image/png",data:"iVBORw0KGgo="}))};
 await assert.rejects(runner.start({...request,allow_images:false}));
 const {id}=await runner.start(request);
 await runner.jobs.get(id).done;
 const result=runner.status(id);
 assert.equal(result.state,"done",result.error);
 assert.equal(result.blocks[0].text,block.text);
 assert.equal(result.blocks[1].text,formula.text);
 assert.deepEqual(result.blocks[1].uncertainSpans,["-","_","^"]);
 assert.equal(calls,1);
 assert.deepEqual(result.operations,[]);
});

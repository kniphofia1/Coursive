import test from "node:test";
import assert from "node:assert/strict";
import {CanvasRunner} from "./canvas-agent.mjs";
import {parseInkBlocks} from "./ink-beautify.mjs";

const ink = ["a","b"].map((id,i)=>({id,cluster:i,color:12,bounds:[0,0,1,1]}));
const glyph = {char:"s",indices:[0],confidence:.99};
const block = {kind:"text",indices:[0],confidence:.98,shape:"",glyphs:[glyph]};
const formula = {...block,kind:"inline_math",indices:[1],glyphs:[{char:"−",indices:[1],confidence:.42}]};
const json = (...blocks)=>JSON.stringify({blocks});

test("reject invented geometry, duplicates, combined marginalia and guesses",()=>{
  for(const output of ["{}", "invalid",json(block),json({...block,indices:[0,1]}),json(block,block),
    json({...block,indices:[2]}), json({...block,glyphs:[{...glyph,char:"switch"}]}), json({...block,glyphs:[{...glyph,indices:[1]}]}), json({...block,confidence:1.1}),json({...block,bounds:[0]})]){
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
 assert.deepEqual(result.blocks[0].glyphs,[{char:"s",sourceStrokeIds:["a"],confidence:.99}]);
 assert.deepEqual(result.blocks[1].glyphs,[{char:"−",sourceStrokeIds:["b"],confidence:.42}]);
 assert.equal(calls,1);
 assert.deepEqual(result.operations,[]);
 pipeline.runtime.completeSimple=async()=>({stopReason:"error",errorMessage:"Error: 401 secret"});
 const failed=await runner.start(request);
 await runner.jobs.get(failed.id).done;
 const auth=runner.status(failed.id);
 assert.equal(auth.state,"error");
 assert.equal(auth.error_code,"auth");
 assert.match(auth.error,/设置/);
 assert.doesNotMatch(JSON.stringify(auth),/secret/);
 pipeline.currentModel=async()=>null;
 const missing=await runner.start(request);
 await runner.jobs.get(missing.id).done;
 assert.equal(runner.status(missing.id).error_code,"unavailable");
});

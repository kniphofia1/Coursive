import test from "node:test";
import assert from "node:assert/strict";
import { seeCanvasImages, VisionFailure } from "./vision.mjs";
import { UsageLedger } from "./usage.mjs";
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { join } from "node:path";
import { tmpdir } from "node:os";

test("vision failures retain only actionable categories and numeric status in the ledger", async t=>{
  const dir=await mkdtemp(join(tmpdir(),"vision-"));
  t.after(()=>rm(dir,{recursive:true,force:true}));
  const usage=new UsageLedger(dir);
  for (const [category,result,status] of [
    ["auth",{stopReason:"error",errorMessage:"401 OAuth failed private-payload"},401],
    ["auth",{stopReason:"error",errorMessage:"Error: 401 private-payload"},401],
    ["rate_limit",Object.assign(new Error("private-payload"),{status:429}),429],
    ["timeout",new DOMException("private-payload","TimeoutError")],
    ["length",{stopReason:"length",content:[{type:"text",text:"private-payload"}]}],
    ["cancelled",{stopReason:"aborted"}],
    ["unavailable",null],
    ["network",new Error("fetch failed private-payload")],
    ["service",{stopReason:"error",errorMessage:"private-payload"}],
  ]) {
    const pipeline = {usage, currentModel:async()=>result && {provider:"sample",id:"reader",input:["image"]},
      runtime:{completeSimple:async()=>{if (result instanceof Error) throw result; return result;}}};
    await assert.rejects(seeCanvasImages(pipeline,[],undefined,"read"), e=>
      e instanceof VisionFailure && e.category===category && !e.message.includes("private-payload"));
    await usage.flush();
    const entry=(await usage.entries()).at(-1);
    assert.equal(entry.ok,false);
    assert.equal(entry.error_category,category);
    assert.equal(entry.status_code,status);
  }
  assert.doesNotMatch(await readFile(join(dir,"usage.jsonl"),"utf8"),/private-payload/);
});

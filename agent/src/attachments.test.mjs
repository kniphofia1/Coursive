import test from "node:test";
import assert from "node:assert/strict";
import {SessionManager} from "@earendil-works/pi-coding-agent";
import {prepareFiles,withFileParts} from "./attachments.mjs";
import {beginTurn,conversationTree} from "./conversation-tree.mjs";

const ref={name:"photo.png",size:3,sha256:"a".repeat(64),source:"chat"};
test("attachment bytes only reach a temporary provider context",async()=>{
 const m=SessionManager.inMemory();
 const parts=await prepareFiles([ref],{input:["image"]},{load:async()=>({bytes:Buffer.from("pixels")})});
 await beginTurn({sessionManager:m},{runId:"file",files:[ref]});
 m.appendMessage({role:"system",content:"system",timestamp:0});
 m.appendMessage({role:"user",content:"why",timestamp:1});
 const messages=m.buildSessionContext().messages;
 const hydrated=withFileParts(messages,parts);
 assert.equal(hydrated.at(-1).content.at(-1).data,"cGl4ZWxz");
 assert.equal(messages.at(-1).content,"why");
 assert.doesNotMatch(JSON.stringify(m.getEntries()),/cGl4ZWxz/);
 assert.deepEqual(conversationTree(m).path[0].files,[ref]);
 await assert.rejects(prepareFiles([ref],{}),/模型/);
 await assert.rejects(prepareFiles([ref],{},{canvas:"nb:other"}),/对话/);
 await assert.rejects(prepareFiles([{...ref,name:"/tmp/photo.png"}],{}),/对话/);
});
test("PDF text is sent in page order and a scanned page requires vision",async()=>{
 const file={...ref,name:"lesson.pdf"};
 const call=async(_,__,{page})=>({page:{count:2,text:"page-"+page}});
 const parts=await prepareFiles([file],{},{call});
 assert.match(JSON.stringify(parts),/page-1.*page-2/);
 await assert.rejects(prepareFiles([file],{},{call:async()=>({page:{count:1,text:""}})}),/模型/);
});

test("cancellation during a PDF preview prevents another daemon page request", async () => {
 const controller = new AbortController();
 const pages = [];
 const call = async (_method, _path, {page}, options) => {
  pages.push(page);
  assert.equal(options?.signal, controller.signal);
  controller.abort();
  return {page:{count:2,text:"one"}};
 };
 await assert.rejects(prepareFiles([{...ref,name:"sample.pdf"}],{}, {signal:controller.signal,call}), {name:"AbortError"});
 assert.deepEqual(pages,[1]);
});

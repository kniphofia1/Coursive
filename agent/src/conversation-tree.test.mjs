import test from "node:test";
import assert from "node:assert/strict";
import {SessionManager,createAgentSession,ModelRuntime,SettingsManager} from "@earendil-works/pi-coding-agent";
import {mkdtemp,rm} from "node:fs/promises";
import {tmpdir} from "node:os";
import {join} from "node:path";
import {detachFile,historyMessages,conversationTree,beginTurn,selectBranch} from "./conversation-tree.mjs";

test("selecting an earlier version restores its descendants across log reload",async t=>{
 const dir=await mkdtemp(join(tmpdir(),"tree-"));
 t.after(()=>rm(dir,{recursive:true,force:true}));
 const m=SessionManager.create(dir,dir);
 const ask=text=>m.appendMessage({role:"user",content:text,timestamp:1});
 const answer=text=>m.appendMessage({role:"assistant",content:[{type:"text",text}],stopReason:"stop",timestamp:2});
 const first=ask("one");answer("A");
 const unanswered=ask("two");
 assert.ok(conversationTree(m).path.every(t=>!t.versions.includes(unanswered)));
 answer("B");
 const modelRuntime=await ModelRuntime.create({authPath:join(dir,"auth.json"),modelsPath:null,allowModelNetwork:false});
 const {session}=await createAgentSession({cwd:dir,agentDir:dir,modelRuntime,sessionManager:m,
  settingsManager:SettingsManager.inMemory(),noTools:"builtin"});
 t.after(()=>session.dispose());
 const replay={fork:first,expected:m.getLeafId(),runId:"r1"};
 await beginTurn(session,replay);
 const pending=ask("one");
 assert.ok(!conversationTree(m).path[0].versions.includes(pending));
 answer("C");
 const history=()=>m.buildSessionContext().messages.map(x=>typeof x.content==="string"?x.content:x.content[0].text);
 assert.deepEqual(history(),["one","C"]);
 await assert.rejects(beginTurn(session,{runId:"r1"}),{status:409});
 const tree=conversationTree(m);
 assert.equal(tree.path[0].version,1);
 await selectBranch(session,tree.path[0].versions[0],tree.activeLeafId);
 assert.deepEqual(history(),["one","A","two","B"]);
 const reopened=SessionManager.open(m.getSessionFile(),dir,dir);
 assert.equal(conversationTree(reopened).path.length,2);
 const back=conversationTree(m);
 await selectBranch(session,back.path[0].versions[1],back.activeLeafId);
 assert.deepEqual(history(),["one","C"]);
 await assert.rejects(selectBranch(session,"invalid",back.activeLeafId),{status:409});
});

test("history and detach match a run even after compaction or a repeated question",async()=>{
 const m=SessionManager.inMemory();
 const hash="b".repeat(64);
 const ask=async(runId,timestamp)=>{
  await beginTurn({sessionManager:m},{runId,files:[{sha256:hash}]});
  const id=m.appendMessage({role:"user",content:"same",timestamp});
  m.appendMessage({role:"assistant",content:[],timestamp:timestamp+1});
  return id;
 };
 const first=await ask("first",1),second=await ask("second",3);
 const copy={...m.getEntry(second).message};
 assert.equal(historyMessages({sessionManager:m,messages:[copy]},m=>m)[0].turnId,second);
 const input={hash,turnId:first,expected:m.getLeafId()};
 detachFile(m,input);
 const tree=conversationTree(m);
 assert.equal(tree.path[0].files,undefined);
 assert.equal(tree.path[1].files[0].sha256,hash);
 assert.throws(()=>detachFile(m,input),{status:409});
});

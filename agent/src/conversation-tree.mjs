// A displayed turn spans a user entry and all following tool and assistant
// entries up to the next question. The SDK remains the sole log writer.
export function conversationTree(manager) {
 const nearest=new Map(), turns=new Map(), groups=new Map(), runs=new Set();
 // The SDK can insert a system message between the run marker and its
 // first user message. Follow the parent chain, never the previous log line.
 const pendingFiles=new Map(), removed=new Map();
 for(const entry of manager.getEntries()){
  if(entry.type!=="custom" || entry.customType!=="coursive.detach")continue;
  const {runId,hash}=entry.data;
  const refs=removed.get(runId)??new Set();
  refs.add(hash);
  removed.set(runId,refs);
 }
 const current=manager.getBranch();
 const selected=new Set(current.map(e=>e.id));
 for (const entry of manager.getEntries()) {
  let owner=nearest.get(entry.parentId) ?? null;
  let run=pendingFiles.get(entry.parentId);
  if (entry.type==="custom" && entry.customType==="coursive.run") {
   runs.add(entry.data.runId);
   run=entry.data;
  }
  if (entry.type==="message" && entry.message.role==="user") {
   const siblings=groups.get(owner)??[];
   groups.set(owner,siblings);
   const files=run?.files?.filter(f=>!removed.get(run.runId)?.has(f.sha256??f.materialId));
   const turn={id:entry.id,parentId:owner,leaf:entry.id,siblings,files,runId:run?.runId};
   siblings.push(turn);
   turns.set(entry.id,turn);
   owner=entry.id;
  }else if(run)pendingFiles.set(entry.id,run);
  if(owner) turns.get(owner).leaf=entry.id;
  nearest.set(entry.id,owner);
 }
 // Propagate the most recently visited descendant, including switch markers.
 const last=new Map();
 const entries=manager.getEntries();
 for(let i=entries.length-1;i>=0;i--){
  const e=entries[i], leaf=last.get(e.id)??e.id;
  if(leaf===e.id && e.message?.role==="user")continue;
  if(!last.has(e.parentId))last.set(e.parentId,leaf);
 }
 const path=[];
 for(const turn of turns.values()){
  if(!selected.has(turn.id))continue;
  // SDK navigation treats a bare user message as an edit. Keep pending
  // questions visible, but never advertise one as a selectable answer.
  const ready=turn.siblings.filter(s=>last.has(s.id));
  const versions=ready.map(s=>last.get(s.id));
  path.push({id:turn.id,runId:turn.runId,parentId:turn.parentId,versions,version:ready.indexOf(turn),...(turn.files?.length?{files:turn.files}:{})});
 }
 return {path,activeLeafId:manager.getLeafId(),runs};
}

const conflict=()=>Object.assign(new Error("会话已变化，请刷新后重试"),{status:409});

export async function selectBranch(session,leaf,expected) {
 const manager=session.sessionManager;
 const tree=conversationTree(manager);
 if(!leaf||expected!==tree.activeLeafId||!tree.path.some(t=>t.versions.includes(leaf)))throw conflict();
 // Reject a stale client pointing directly at an unanswered question.
 const target=manager.getEntry(leaf);
 if(target?.message?.role==="user") throw conflict();
 if((await session.navigateTree(leaf)).cancelled)throw conflict();
 manager.appendCustomEntry("coursive.leaf",{activeLeafId:leaf});
}

export async function beginTurn(session,{fork,runId,expected,files}) {
 const manager=session.sessionManager;
 // Ordinary turns only need duplicate detection. Building every branch and
 // file projection here would delay the first stream event for long chats.
 if(runId && !/^[a-zA-Z0-9_-]{1,96}$/.test(runId))throw conflict();
 if(fork) {
  const tree=conversationTree(manager);
  if(tree.runs.has(runId))throw conflict();
  if(!runId||expected!==tree.activeLeafId||!tree.path.some(t=>t.id===fork))throw conflict();
  if((await session.navigateTree(fork)).cancelled)throw conflict();
 }
 else if(runId && manager.getEntries().some(e => e.type === "custom" &&
  e.customType === "coursive.run" && e.data.runId === runId))throw conflict();
 if(runId)manager.appendCustomEntry("coursive.run",{runId,fork,files});
}

// The log remains append-only. Each marker releases just one run's claim.
export function detachFile(manager,{turnId,expected,hash}){
 const tree=conversationTree(manager);
 const turn=tree.path.find(t=>t.id===turnId);
 if(expected!==tree.activeLeafId||!turn?.runId||!/^[a-f0-9]{64}$/.test(hash)||
    !turn.files?.some(f=>(f.sha256??f.materialId)===hash))throw conflict();
 manager.appendCustomEntry("coursive.detach",{runId:turn.runId,hash});
}

// Compaction may drop earlier messages. Match retained SDK entries by
// identity, falling back to a unique timestamp/content pair for SDK copies.
export function historyMessages(session,render){
 const ids=new Map(), keys=new Map();
 const key=m=>JSON.stringify([m.timestamp,m.content]);
 for(const e of session.sessionManager.getBranch()){
  if(e.type!=="message"||e.message.role!=="user")continue;
  ids.set(e.message,e.id);
  const k=key(e.message);
  keys.set(k,keys.has(k)?null:e.id);
 }
 return session.messages.map(m=>{
  const view=render(m);
  return view?.role==="user"?{...view,turnId:ids.get(m)??keys.get(key(m))}:view;
 }).filter(Boolean);
}

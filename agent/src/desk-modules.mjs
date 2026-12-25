// Keep a request on one complete registry generation. Reload relative imports
// (including JSON schemas) together, even after the whole bundle is replaced.
import {readdir,stat} from "node:fs/promises";
import {registerHooks} from "node:module";

const root=new URL("./",import.meta.url);
registerHooks({resolve(specifier,context,next){
 const result=next(specifier,context);
 if(context.parentURL?.startsWith(root.href) && result.url.startsWith(root.href)){
  const generation=new URL(context.parentURL).searchParams.get("registry");
  if(generation){
   const url=new URL(result.url);
   url.searchParams.set("registry",generation);
   return {...result,url:url.href};
  }
 }
 return result;
}});

async function fingerprint(){
 const files=(await readdir(new URL("tool-registry/",root))).sort()
  .filter(f=>/\.(mjs|json)$/.test(f)).map(f=>"tool-registry/"+f);
 files.push("desk-guidance.mjs","desk-tools.mjs","desk-app.mjs","desk-connection.mjs");
 return (await Promise.all(files.map(async file=>{
  const info=await stat(new URL(file,root),{bigint:true});
  return [file,info.ino,info.mtimeNs,info.size].join(":");
 }))).join("|");
}

export async function watchRegistry(grant,notify){
 let revision="",serial=0,polling=false,current;
 async function refresh(){
  if(polling)return;
  polling=true;
  try{
   const start=await fingerprint();
   if(start===revision)return;
   const tag="?registry="+(++serial);
   const [tools,guide,adapter]=await Promise.all([
    import("./tool-registry/index.mjs"+tag),
    import("./desk-guidance.mjs"+tag),
    import((grant.key?"./desk-tools.mjs":"./desk-app.mjs")+tag),
   ]);
   const client=grant.key?adapter.deskClient(grant.url,grant.key):adapter.appDeskClient();
   const registry=new tools.ToolRegistry(new tools.ExecutionContext(grant.key?"scoped":"app",
    {identity:"stdio",receiptScope:"session"}),[],client);
   if(!registry.list().length || registry.list().some(t=>!t.inputSchema?.properties) ||
      typeof guide.validateArguments!=="function" || typeof guide.toolFailure!=="function" ||
      typeof guide.instructions!=="function" || start!==await fingerprint())throw Error("Incomplete tool installation");
   current={registry,client,...guide};
   if(revision)notify();
   revision=start;
  }finally{polling=false;}
 }
 await refresh();
 const timer=setInterval(()=>{void refresh().catch(()=>{});},750);
 timer.unref();
 return {read:()=>current,close:()=>clearInterval(timer)};
}

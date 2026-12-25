export function literalOrigin(value){
 if(typeof value!=="string"||!/^http:\/\/(?:127\.0\.0\.1|\[::1\])(?::[0-9]+)?\/?$/.test(value))throw Error("无效的本机画布连接");
 return new URL(value).origin;
}
import {deskTools} from "./tool-registry/scoped.mjs";
export {deskTools};
export function deskClient(url, key, onLease) {
 const origin = literalOrigin(String(url));
 if(!key)throw new Error("画布会话未授权");
 return async (name,args,signal) => {
  if(!deskTools.some(t=>t.name===name)) throw new Error("未知的画布操作");
  const res=await fetch(new URL("/desk/tool/"+name,origin),{method:"POST",redirect:"error",headers:{Authorization:"Bearer "+key,"Content-Type":"application/json"},signal,body:JSON.stringify(args)});
  const result=await res.json();
  if(!res.ok)throw Object.assign(new Error(result.error??"画布操作失败"),{status:res.status});
  onLease?.(res.headers.get("x-coursive-session-expires"),res.headers.get("x-coursive-lease-status"));
  if(result.mimeType==="image/png" && typeof result.data==="string")return [{type:"image",mimeType:result.mimeType,data:result.data}];
  return [{type:"text",text:JSON.stringify(result)}];
 };
}

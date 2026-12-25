import {readFileSync,lstatSync} from "node:fs";
import {fileURLToPath} from "node:url";
import {dirname,join} from "node:path";
import {readStoredJSON} from "./stored-json.mjs";

const skills=new Map();
for(const id of ["handout","socratic"]){
 const file=fileURLToPath(new URL("../skills/"+id+"/SKILL.md",import.meta.url));
 // The WebKit file bridge accepts canonical paths only. Check each parent
 // without the trailing slash that would also make lstat follow a symlink.
 for(const path of [file,dirname(file),dirname(dirname(file))]){
  if(lstatSync(path).isSymbolicLink())throw Error("内置技能路径无效");
 }
 const md=readFileSync(file,"utf8");
 const match=/^---\r?\nname: (\w+)\r?\ndescription: ([^\r\n]+)\r?\n---\r?\n([\s\S]+)$/.exec(md);
 if(match?.[1]!==id || md.length>12000)throw Error("内置技能清单无效");
 skills.set(id,Object.freeze({label:match[2],tools:[],words:id,playbook:match[3].trim()}));
}
export const skillGroups=Object.freeze(Object.fromEntries(skills));
export function skillPrompt(id,prefs={}){
 const selected=id|| (prefs.socratic?.active?"socratic":"");
 if(!selected)return "";
 const definition=skills.get(selected);
 if(!definition)throw Error("未知内置技能");
 const options=preferences(prefs.socratic);
 const style=selected==="socratic"?"\n引导力度 "+options.style+"，提示次数 "+options.reveal_after:"";
 return "\n\n"+definition.playbook+style;
}
export function preferences(input={}){
 const n=input?.reveal_after;
 return {active:input?.active===true,style:input?.style==="严格"?"严格":"温和",reveal_after:Number.isInteger(n)&&n>=1&&n<=6?n:2};
}
export async function migrateSocratic(dataDir,pipeline){
 const state=await readStoredJSON(join(dataDir,"plugins.json"),{});
 const old=state.plugins?.socratic;
 if(!old || old.source!=="bundled:socratic")return;
 if(!pipeline.prefs.socratic){
  const data=await readStoredJSON(join(dataDir,"plugins","data","socratic","storage.json"),{});
  await pipeline.setPrefs({socratic:preferences({...old.settings,active:old.enabled && data.active})});
 }
 return true;
}

import test from "node:test";
import assert from "node:assert/strict";
import {copyFile,mkdtemp,readFile,rm,mkdir,symlink,writeFile} from "node:fs/promises";
import {join} from "node:path";
import {fileURLToPath,pathToFileURL} from "node:url";
import {tmpdir} from "node:os";
import {migrateSocratic,skillGroups,skillPrompt} from "./builtin-skills.mjs";
import {CanvasWorkspace} from "./canvas-workspace.mjs";
import {CanvasCourseSources} from "./canvas-course-sources.mjs";
import {CanvasToolScope} from "./canvas-agent.mjs";

test("packaged playbooks reject a redirected skills directory",async t=>{
 const dir=await mkdtemp(join(tmpdir(),"coursive-playbooks-"));
 t.after(()=>rm(dir,{force:true,recursive:true}));
 const src=join(dir,"src");
 await mkdir(src);
 for(const file of ["builtin-skills.mjs","stored-json.mjs"]){
  await copyFile(new URL(file,import.meta.url),join(src,file));
 }
 await symlink(fileURLToPath(new URL("../skills",import.meta.url)),join(dir,"skills"),"junction");
 await assert.rejects(import(pathToFileURL(join(src,"builtin-skills.mjs"))),/内置技能路径无效/);
});

test("only packaged playbooks, no additional tools, and one-time tutoring preferences",async t=>{
 const dir=await mkdtemp(join(tmpdir(),"coursive-skills-"));
 t.after(()=>rm(dir,{force:true,recursive:true}));
 assert.throws(()=>skillPrompt("../plugins"));
 assert.deepEqual(Object.keys(skillGroups),["handout","socratic"]);
 assert.deepEqual(skillGroups.handout.tools,[]);
 assert.match(skillPrompt("handout"),/stage_only=true/);
 const storage=join(dir,"plugins","data","socratic");
 await mkdir(storage,{recursive:true});
 await writeFile(join(dir,"plugins.json"),JSON.stringify({plugins:{socratic:{enabled:true,source:"bundled:socratic",settings:{style:"严格",reveal_after:5}}}}));
 await writeFile(join(storage,"storage.json"),JSON.stringify({active:true}));
 const pipeline={prefs:{},async setPrefs(p){this.prefs=p;}};
 await migrateSocratic(dir,pipeline);
 assert.deepEqual(pipeline.prefs.socratic,{active:true,style:"严格",reveal_after:5});
 assert.match(skillPrompt("",pipeline.prefs),/提示梯度[\s\S]*严格[\s\S]*5/);
 pipeline.prefs.socratic.active=false;
 await migrateSocratic(dir,pipeline);
 assert.equal(skillPrompt("",pipeline.prefs),"");
});

test("handout reuses daemon evidence from a catalog read, stages only and refuses unsupported claims",async()=>{
 const source={id:"source",lecture_id:"lesson",path:"materials/notes.md",label:"Notes",offset:0};
 const text="😀 an original passage.";
 const course=new CanvasCourseSources(async()=>[source],"/canvas");
 const scope=new CanvasToolScope({sources:[]},{course});
 const workspace=scope.workspace=new CanvasWorkspace({base:"/canvas",manifest:{cards:[]},chips:[]},
  {drawer:{viewport:[0,0,500,500],skill:"handout",auto_apply:true},question:"第二章",conversation_id:"session",turn_id:"turn"},
  {id:"run"},{revision:1},null,async(_method,path,args)=>{
   assert.match(path,/auto_apply=0/);
   const tool=path.split("?")[0].split("/").at(-1);
   if(tool==="list_canvas_cards")return {base:"before",cards:[],ink_bounds:[],layers:[{id:"main"}]};
   if(tool==="read_course_source")return {source:{...source,text,end:text.length,fingerprint:"verified",availability:"readable"},anchor:{id:"anchor",fingerprint:"verified"},source_token:"proof"};
   assert.equal(tool,"propose");
   assert.equal(args.stage_only,true);
   assert.deepEqual(args.operations[0].sources,["proof"]);
   return {state:"pending"};
  });
 await scope.execute("search_course_materials",{query:"notes"});
 const op={op:"add",id:"new",text:"Note"};
 await assert.rejects(workspace.propose({operations:[op]}),/核实/);
 await assert.rejects(workspace.propose({operations:[{...op,sources:["forged"]}]}),/引用/);
 const read=await scope.execute("read_course_source",{source_id:"source"});
 const {passages}=JSON.parse(read.content[0].text);
 await workspace.propose({operations:[{...op,evidence_ids:[passages[0].evidence_id]}]});
 assert.equal(workspace.view.canvas_receipt.state,"pending");
});

test("android workspace packager includes built-in skills",async()=>{
 const script=await readFile(new URL("../../app/android/workspace/prepare.py",import.meta.url),"utf8");
 const match=/for rel in \[([^\]]+)\]:/.exec(script);
 assert.ok(match,"missing agent archive entry list in prepare.py");
 for(const entry of ["package.json","package-lock.json","src","plugins","skills"]){
  assert.match(match[1],new RegExp(`["']${entry.replace(".","\\.")}["']`),`prepare.py must package ${entry}`);
 }
});

import {readFile} from "node:fs/promises";
import test from "node:test";
import assert from "node:assert/strict";
import {generate} from "../scripts/generate-desk-policy.mjs";
import {ToolRegistry,ExecutionContext} from "./tool-registry/index.mjs";

test("PublicToolSnapshot and SchemaParity",async()=>{
 const snapshot=JSON.parse(await readFile(new URL("./tool-registry/public.snapshot.json",import.meta.url)));
 for(const surface of ["app","scoped","desk"]){
  const registry=new ToolRegistry(new ExecutionContext(surface),[{name:"change_settings"}]);
  assert.deepEqual(registry.list(),surface==="app"?snapshot.app:snapshot.app.filter(t=>snapshot.scoped.includes(t.name)));
  for(const name of ["change_settings","delete_files"])await assert.rejects(registry.execute(name));
 }
 const actual=await readFile(new URL("../../daemon/internal/server/desk_policy_gen.go",import.meta.url),"utf8");
 const rows=source=>[...source.matchAll(/"([a-z_]+)":\s*\{(.*?)\}/g)].map(([,name,fields])=>[name,fields]);
 assert.equal(rows(actual).length,34);
 assert.deepEqual(rows(actual),rows(generate()));
});

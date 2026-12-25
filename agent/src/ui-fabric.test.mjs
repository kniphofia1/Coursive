import test from "node:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { compactFabricHistory, UI_FABRIC, uiFabricHint, uiFabricPrompt, compactUiBlocks, quotationText, validateFabricNote } from "./ui-fabric.mjs";

test("six base lines, two example limit, plain preference and no task prompt", () => {
  assert.equal(UI_FABRIC.split("\n").length, 6);
  assert.equal(uiFabricHint("什么是概率？"), "");
  assert.equal(uiFabricPrompt("hello"), "\n"+UI_FABRIC);
  assert.equal(uiFabricPrompt("自测", {}, "task"), "");
  assert.doesNotMatch(uiFabricPrompt("绘图", {plainReplies:true}), /expr:/);
  assert.doesNotMatch(uiFabricPrompt("推导 比较 闪卡"),/ui:(steps|flow|compare|cards)/);
  for (const question of ["绘图","调参","考考我"]) assert.equal(uiFabricHint(question).split("\n").length, 3);
  assert.equal(uiFabricHint("推导公式并画图").split("\n\n").length,2);
});

test("formula hint stays on the cross-stack formula contract", () => {
  const hint = uiFabricHint("请调参比较这个公式");
  assert.match(hint, /ui:formula\nexpr: a\^2\nparam a:/);
  assert.match(uiFabricPrompt("请调参"), /ui:formula 用 tex:、expr:/);
});

test("code fences retain bytes in replay but only teaching prose is evidence", () => {
  const code = "````dart\n```ui:steps\nhidden\n```\n````";
  const md = code+"\n~~~ui:steps\ntitle： 证明\nquote";
  assert.equal(compactUiBlocks(md),code+"\n[已展示交互组件: 证明 (ui:steps)]");
  assert.match(quotationText(md),/quote/);
  assert.doesNotMatch(quotationText(md),/hidden/);
});

test("workspace text bounds and proposal-scoped citations also apply to components",()=>{
  const md="```ui:steps\n1. A | [[e:e1]]\n```";
  validateFabricNote(md,["e1"]);
  assert.throws(()=>validateFabricNote(md,["e2"]));
  assert.throws(()=>validateFabricNote("```ui:actions\n- open_source: e2\n```",["e1"]));
  assert.throws(()=>validateFabricNote("```ui:steps\n1. `[[e:e2]]`\n```",["e1"]));
  assert.throws(()=>validateFabricNote("a".repeat(12001)));
});

import {matchesCanvasPaste} from "./ui-fabric.mjs";
test("receipt checks the entire promoted block and excludes composer actions",()=>{
  const block="```ui:steps\ntitle: Test\n1. abc [[e:e1]]\n```";
  const turn={answer:block+"\n```ui:actions\n- ask: more\n```"};
  const pin="# Test\n\n"+block.replace("[[e:e1]]","");
  assert.ok(matchesCanvasPaste(turn,pin));
  assert.ok(matchesCanvasPaste(turn,pin.slice(8)+"\n"));
  assert.ok(!matchesCanvasPaste(turn,pin+" forged"));
  assert.ok(!matchesCanvasPaste(turn,"abc"));
});

import {assembleAnswer, invalidQuotations} from "./canvas-agent.mjs";
const scope = {
  evidence: new Map([["e1", {id:"e1", source_id:"src"}]]),
  texts: new Map([["src", "原文"]])
};
test("inline and indented code cannot suppress later citation checks", () => {
  for (const prefix of ["```x```", "    ```python", "\t```python", "    ~~~"]) {
    const md = prefix + "\n“这段直接引文完全不存在于该证据中。”[[e:e1]]";
    assert.deepEqual(invalidQuotations(md, scope), ["e1"], prefix);
    assert.throws(() => validateFabricNote(prefix + "\n```ui:steps\n1. [[e:e99]]\n```"));
  }
  const code = "   ```txt\n    ```\n# example\n\t```\n   ````\t";
  assert.doesNotMatch(quotationText(code), /example/);
});

test("numbered source actions require a current proof and retain it in answer order", () => {
  for (const bullet of ["1. ", "2)　", "- ", "* ", ""]) {
    for (const id of ["e1", "[[e:e1]]"]) {
      const md = "~~~ui:actions\n" + bullet + "open_source：" + id + " context\n~~~";
      assert.throws(() => validateFabricNote(md, []));
      validateFabricNote(md, ["e1"]);
      assert.deepEqual(assembleAnswer(md, scope.evidence).evidence, [...scope.evidence.values()]);
    }
  }
});

test("base guidance matches its measured cl100k_base budget", () => {
  // Reproduce with python3 scripts/measure-ui-prompt.py. Pin the exact text
  // so offline CI cannot reuse the measurement after a wording change.
  const measurement = {sha256:"ac72ea98395c617fcb4255c4a7447cf83d8b854191c8f41be3cdfc98935d941f", tokens:252};
  assert.equal(createHash("sha256").update(UI_FABRIC).digest("hex"),measurement.sha256);
  assert.ok(measurement.tokens<=280);
});

test("standard chat compacts old assistant text without editing tools or stored turns", () => {
  const text="~~~ui:check\nq: example\n~~~";
  const tool={type:"toolCall",name:"lookup",arguments:{text}};
  const history=[1,2,3].flatMap(()=>[
    {role:"user",content:text},
    {role:"assistant",content:[tool]},
    {role:"toolResult",content:text},
    {role:"assistant",content:[{type:"text",text}]}
  ]);
  history.push({role:"user",content:"continue"});
  const result=compactFabricHistory(history);
  assert.match(result[3].content[0].text,/已展示交互组件/);
  assert.equal(result[1].content[0],tool);
  assert.equal(result[0].content,text);
  assert.equal(result[2].content,text);
  assert.deepEqual(result.slice(4),history.slice(4));
  assert.equal(history[3].content[0].text,text);
});

test("paste identity binds the exact block and its duplicate occurrence", () => {
  const block="~~~ui:steps\ntitle: Notes\n1. Go\n~~~";
  const hash=v=>createHash("sha256").update(v).digest("hex").slice(0,16);
  const key=hash(block), text="# Notes\n\n"+block;
  const turn={answer:block+"\n"+block};
  assert.ok(matchesCanvasPaste(turn,text,key));
  assert.ok(matchesCanvasPaste(turn,text,hash(key+"/1")));
  assert.ok(!matchesCanvasPaste(turn,text,hash(key+"/2")));
  assert.ok(!matchesCanvasPaste(turn,turn.answer,key));
});

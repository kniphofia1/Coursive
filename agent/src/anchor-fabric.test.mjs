import assert from "node:assert/strict";
import test from "node:test";
import { CanvasWorkspace } from "./canvas-workspace.mjs";

test("term proposals validate Fabric citations before forwarding a staged link", async () => {
  const writes = [];
  const workspace = new CanvasWorkspace(
    { base: "/canvas", manifest: { cards: [] } },
    { question: "Define velocity", drawer: { proposal_grant: true, viewport: [0, 0] } },
    { id: "run" }, { revision: 1 }, () => {},
    async (_, path, body) => {
      if (path.includes("/list_canvas_cards?")) {
        return { base: "b", ink_bounds: [], cards: [], layers: [{ id: "main" }] };
      }
      assert.match(path, /\/workspace\/propose\?/);
      writes.push(body);
      return { staged: true };
    },
  );
  workspace.tokens.set("e1", "read-token");
  const term = { op: "upsert_term_card", id: "v", scope: "science", slug: "velocity",
    title: "Velocity", text: "~~~ui:steps\n1. Velocity | [[e:e2]]\n~~~", evidence_ids: ["e1"] };
  const link = { op: "link_anchor", id: "l", source: { card: "a", kind: "card" },
    target: { card: "v", kind: "card" }, relation: "define", preview: "Velocity" };
  const propose = () => workspace.execute("propose", { title: "Definition", stage_only: true, operations: [term, link] });
  await assert.rejects(propose, /本轮证据/);
  assert.equal(writes.length, 0);
  term.text = term.text.replace("e2", "e1");
  await propose();
  assert.equal(writes.length, 1);
  assert.equal(writes[0].stage_only, true);
  assert.deepEqual(writes[0].operations[0].sources, ["read-token"]);
  assert.equal(writes[0].operations[0].text, term.text);
  assert.deepEqual(writes[0].operations[1], link);
});

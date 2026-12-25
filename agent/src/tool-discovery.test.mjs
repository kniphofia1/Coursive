import assert from "node:assert/strict";
import test from "node:test";
import { createTools, TURN_TOOL_BUDGET } from "./tools.mjs";

function discovery(plugin, kind = "chat") {
	const loaded = [];
	const conv = { kind, load: names => loaded.push(names) };
	const groups = { ["plugin:" + plugin]: { label: plugin, words: "custom", tools: [plugin], descriptions: { [plugin]: "First. Second." } } };
	const find = createTools(conv, groups).find(tool => tool.name === "find_tools");
	return { loaded, find, conv };
}

test("tool discovery isolates session groups, descriptions, playbooks and turn budgets", async () => {
	const a = discovery("alpha"), b = discovery("beta");
	for (const { loaded, find, conv } of [a, b]) {
		const plugin = loaded === a.loaded ? "alpha" : "beta";
		const answer = await find.execute("q", { query: "CUSTOM" });
		assert.deepEqual(answer.details.loaded, [plugin]);
		assert.deepEqual(loaded[0], [plugin]);
		assert.match(answer.content[0].text, /First\./);
		assert.doesNotMatch(answer.content[0].text, /Second/);
		const notes = await find.execute("n", { groups: ["notes", "notes"] });
		assert.ok(notes.details.loaded.includes("view_slides"));
		assert.equal(notes.details.loaded.filter(name => name === "save_note").length, 1);
		assert.match(notes.content[0].text, /写课堂笔记的流程/);
		conv.calls = TURN_TOOL_BUDGET;
		await assert.rejects(find.execute("limit", { query: "custom" }), /上限/);
		assert.equal(loaded.length, 2);
	}
	const { find, loaded } = discovery("sandbox", "task");
	await find.execute("not-available", { groups: ["socratic"] });
	assert.deepEqual(loaded, []);
});

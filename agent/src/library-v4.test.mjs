import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";

test("shared v4 passages use UTF-16 offsets and integer media clocks", () => {
 const {canvas,links} = JSON.parse(readFileSync(new URL("../../daemon/internal/testfixture/v4/library.json", import.meta.url)));
 const memo = canvas.objects.find(card => card.id === "memo");
 const [text, pdf, video] = memo.sources;
 assert.equal(memo.text.slice(text.start, text.end), text.quote);
 assert.equal(pdf.page, 1);
 const query = new URL(links[0]).searchParams;
 assert.equal(video.time_start_ms, Number(query.get("start_ms")));
 assert.equal(video.time_end_ms, Number(query.get("end_ms")));
});

// Local integration fixture. Run against a freshly built daemon with its
// native PDF renderer. Requires ffmpeg and ffprobe. The model endpoint and UI actions are simulated.
import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { randomUUID } from "node:crypto";
import { once } from "node:events";
import { mkdtemp, readFile, mkdir, writeFile, readdir, rm } from "node:fs/promises";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as wait } from "node:timers/promises";
import { fileURLToPath } from "node:url";

const binary = process.argv[2];
if (!binary) throw Error("Pass the daemon executable as the only argument");
const root = await mkdtemp(join(tmpdir(), "space-e2e-"));
const token = randomUUID(),
  calls = [],
  children = new Set();
const model = createServer(async (req, res) => {
  let body = "";
  for await (const chunk of req) body += chunk;
  const input = JSON.parse(body);
  calls.push(input.messages);
  res.writeHead(200, { "Content-Type": "text/event-stream" });
  const select = JSON.stringify(input.messages.at(-1)).match(/Make a review card for selection: (folio-\d+)/);
  const discover = input.messages.at(-1).tool_call_id === "call_discover";
  const tool = select ? "find_tools" : discover ? "review-lab__make_cards" : null;
  const args = select
    ? { groups: ["plugin:review-lab"] }
    : discover
      ? {
          cards: [
            {
              front: "What did you select?",
              back: JSON.stringify(input.messages).match(/Make a review card for selection: (folio-\d+)/)[1],
            },
          ],
        }
      : null;
  if (tool && !input.tools?.some((t) => t.function.name === tool)) {
    res.end("data: [DONE]\n\n");
    return;
  }
  const deltas = tool
    ? [
        {
          role: "assistant",
          tool_calls: [
            {
              index: 0,
              id: select ? "call_discover" : "call_selection",
              type: "function",
              function: { name: tool, arguments: JSON.stringify(args) },
            },
          ],
        },
        {},
      ]
    : [{ role: "assistant", content: "reading " }, { content: "response " + calls.length }, {}];
  for (const delta of deltas) {
    res.write(
      "data: " +
        JSON.stringify({
          id: "turn-" + calls.length,
          object: "chat.completion.chunk",
          model: "demo",
          created: 1,
          choices: [
            { index: 0, delta, finish_reason: Object.keys(delta).length ? null : tool ? "tool_calls" : "stop" },
          ],
        }) +
        "\n\n",
    );
  }
  res.end("data: [DONE]\n\n");
});
model.listen(0, "127.0.0.1");
await once(model, "listening");

function paper() {
  const objects = [
    "<< /Type /Catalog /Pages 2 0 R >>",
    "<< /Type /Pages /Kids [4 0 R 6 0 R] /Count 2 >>",
    "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
  ];
  for (let i = 1; i <= 2; i++) {
    const content = "BT /F1 16 Tf 25 120 Td (folio-" + i + ") Tj ET\n";
    objects.push(
      "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 240 180] /Resources << /Font << /F1 3 0 R >> >> /Contents " +
        (3 + 2 * i) +
        " 0 R >>",
      "<< /Length " + content.length + " >>\nstream\n" + content + "endstream",
    );
  }
  let doc = "%PDF-1.4\n";
  const offsets = [];
  for (const [i, obj] of objects.entries()) {
    offsets.push(String(doc.length).padStart(10, "0"));
    doc += i + 1 + " 0 obj\n" + obj + "\nendobj\n";
  }
  const xref = doc.length;
  return Buffer.from(
    doc +
      "xref\n0 8\n0000000000 65535 f \n" +
      offsets.map((n) => n + " 00000 n \n").join("") +
      "trailer\n<< /Size 8 /Root 1 0 R >>\nstartxref\n" +
      xref +
      "\n%%EOF\n",
  );
}

async function boot(device, agent) {
  const data = join(root, device, "data"),
    lib = join(root, device, "library");
  await mkdir(join(data, "agent"), { recursive: true });
  const args = ["-data", data, "-library", lib];
  if (agent) {
    args.push(
      "-node",
      process.execPath,
      "-agent",
      fileURLToPath(new URL("../agent/src/host.mjs", import.meta.url)),
    );
    const settings = {
      "models.json": {
        providers: {
          "local-test": {
            api: "openai-completions",
            apiKey: "local-only",
            baseUrl: "http://127.0.0.1:" + model.address().port + "/v1",
            models: [{ id: "demo", name: "demo", input: ["text", "image"] }],
          },
        },
      },
      "model-choice.json": { version: 1, provider: "local-test", model: "demo", vision: "" },
    };
    for (const [file, value] of Object.entries(settings))
      await writeFile(join(data, "agent", file), JSON.stringify(value));
  }
  const proc = spawn(resolve(binary), args, {
    env: { HOME: root, PATH: process.env.PATH, COURSIVE_TOKEN: token, XDG_DATA_HOME: data },
    stdio: ["ignore", "pipe", "inherit"],
  });
  children.add(proc);
  const close = async () => {
    if (proc.exitCode == null && proc.signalCode == null) {
      const exit = once(proc, "exit");
      proc.kill("SIGINT");
      await exit;
    }
    children.delete(proc);
  };
  const port = await new Promise((ok, fail) => {
    const timer = setTimeout(() => fail(Error("daemon startup timeout")), 30000);
    let output = "";
    proc.stdout.on("data", (chunk) => {
      output += chunk;
      const m = /COURSIVE_READY (\{.*\})/.exec(output);
      if (m) {
        clearTimeout(timer);
        ok(JSON.parse(m[1]).port);
      }
    });
    proc.once("exit", () => {
      clearTimeout(timer);
      fail(Error("daemon stopped"));
    });
  });
  const request = async (method, path, body, format = "json") => {
    const raw = Buffer.isBuffer(body);
    const r = await fetch("http://127.0.0.1:" + port + path, {
      method,
      headers: {
        authorization: "Bearer " + token,
        "content-type": raw ? "application/octet-stream" : "application/json",
      },
      body: raw ? body : JSON.stringify(body),
      signal: AbortSignal.timeout(45000),
    });
    if (!r.ok) throw Error(path + " " + r.status + " " + (await r.text()).slice(0, 250));
    if (format === "bytes") return Buffer.from(await r.arrayBuffer());
    if (format === "stream")
      return (await r.text())
        .split("\n")
        .filter((l) => l.startsWith("data: "))
        .map((l) => JSON.parse(l.slice(6)));
    return r.json();
  };
  if (agent)
    for (let i = 0; i < 100; i++) {
      if (await request("GET", "/agent/health").catch(() => false)) break;
      await wait(150);
    }
  const sync = async () => {
    await request("PUT", "/api/sync", { kind: "folder", local_folder: join(root, "exchange") });
    await request("POST", "/api/sync/run");
    for (let i = 0; i < 300; i++) {
      const status = await request("GET", "/api/sync");
      if (!status.running && status.last) {
        assert.ok(!status.last.error && !status.last.partial, JSON.stringify(status.last));
        return;
      }
      await wait(100);
    }
    throw Error("sync timeout");
  };
  return { request, close, sync, data, lib };
}

try {
  await mkdir(join(root, "exchange"));
  let a = await boot("first", true);
  const personal = "space:personal";
  assert.deepEqual(
    (await a.request("GET", "/api/spaces")).map((s) => s.spaceId),
    [personal],
  );
  const pdf = paper();
  const ref = await a.request("POST", "/api/attachments?name=notes.pdf", pdf);
  assert.equal(ref.source, "chat");
  assert.equal((await a.request("GET", "/api/canvases/space%3Apersonal/folder")).items.length, 0);
  console.log("✓ empty Personal Space and hidden PDF");
  let sid;
  const ask = async (message, extra = {}) => {
    const events = await a.request(
      "POST",
      "/agent/chat",
      { session_id: sid, message, runId: randomUUID(), ...extra },
      "stream",
    );
    sid = events[0].session_id;
    assert.ok(
      events.some((e) => e.type === "text"),
      JSON.stringify(events).slice(-700),
    );
    const done = events.at(-1);
    assert.equal(done.type, "done");
    return done;
  };
  const first = await ask("explain-this", { files: [ref] });
  assert.match(JSON.stringify(calls[0]), /folio-2/);
  const pixel = Buffer.from(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=",
    "base64",
  );
  const photo = await a.request("POST", "/api/attachments?name=pixel.png", pixel);
  assert.equal(photo.source, "chat");
  const second = await ask("second-question", { files: [photo] });
  assert.match(JSON.stringify(calls.at(-1)), /data:image\/png;base64,/);
  const fork = await ask("different-question", {
    files: [ref],
    fork: first.path[0].id,
    expected: second.activeLeafId,
  });
  assert.equal(fork.path.length, 1);
  assert.equal(fork.path[0].versions.length, 2);
  assert.doesNotMatch(JSON.stringify(calls.at(-1)), /second-question|data:image/);
  const session = "/agent/sessions/" + sid;
  const original = await a.request("POST", session + "/branch", {
    leaf: fork.path[0].versions[0],
    expected: fork.activeLeafId,
  });
  assert.equal(original.path.length, 2);
  await a.close();
  a = await boot("first", true);
  const restored = await a.request("GET", session);
  assert.equal(restored.path.length, 2);
  assert.equal(restored.path[0].files[0].sha256, ref.sha256);
  assert.equal(restored.path[1].files[0].sha256, photo.sha256);
  const logs = join(a.data, "agent", "sessions");
  for (const file of await readdir(logs)) {
    if (!file.endsWith(".jsonl")) continue;
    const entries = (await readFile(join(logs, file), "utf8"))
      .trim()
      .split("\n")
      .map((l) => JSON.parse(l));
    assert.doesNotMatch(JSON.stringify(entries), /iVBORw0KGgo|folio-1|data:image/);
    for (const entry of entries.filter((e) => e.customType === "coursive.run"))
      assert.doesNotMatch(JSON.stringify(entry), /base64|folio-1|\/Users\/|\/tmp\//);
  }
  console.log("✓ streamed answers, regeneration, original branch and process restart");
  for (const page of [1, 2]) {
    const v = await a.request("POST", "/api/attachments/preview", { ref, page });
    assert.match(v.page.text, new RegExp("folio-" + page));
    assert.equal(v.page.count, 2);
    assert.ok(v.image.length > 100);
  }
  await a.sync();
  const b = await boot("second", false);
  await b.sync();
  assert.deepEqual(await b.request("POST", "/api/attachments/file", { ref }, "bytes"), pdf);
  assert.match((await b.request("POST", "/api/attachments/preview", { ref, page: 2 })).page.text, /folio-2/);
  assert.deepEqual(await b.request("POST", "/api/attachments/file", { ref: photo }, "bytes"), pixel);
  await b.close();
  console.log("✓ native PDF pages and folder sync between isolated daemon roots");
  const board = await a.request("POST", "/api/canvases", { title: "Study" });
  let saved;
  for (let i = 0; i < 2; i++) {
    await a.request("POST", "/api/attachments/place", { ref, target: board.id });
    saved = await a.request("POST", "/api/attachments/save", { ref, target: personal });
  }
  assert.deepEqual(restored.messages.filter(m => m.role === "user").map(m => m.turnId),restored.path.map(t=>t.id));
  const removePhoto = "/api/attachments/" + photo.sha256;
  await assert.rejects(a.request("DELETE", removePhoto), /409/);
  const detached = await a.request("POST", session + "/detach", {
    turnId: restored.path[1].id, expected: restored.activeLeafId, hash: photo.sha256,
  });
  assert.equal(detached.path[1].files, undefined);
  assert.equal(detached.path[0].files[0].sha256, ref.sha256);
  await a.request("DELETE", removePhoto);
  await a.sync();
  const peer = await boot("second", false);
  await peer.sync();
  await assert.rejects(peer.request("POST", "/api/attachments/file", { ref: photo }, "bytes"), /404/);
  await peer.close();
  console.log("✓ authenticated detach, reference guard and synchronized deletion");
  await a.request("DELETE", session);
  const doc = await a.request("GET", "/api/notebooks/" + board.id.slice(3) + "/canvas");
  assert.equal(doc.objects.length, 1);
  assert.deepEqual(await readFile(join(a.lib, doc.objects[0].source)), pdf);
  assert.deepEqual(await a.request("POST", "/api/attachments/file", { ref: saved }, "bytes"), pdf);
  console.log("✓ duplicate promotion and independent assets after deleting chat");
  // Course workflow. The caller simulates a text selection and approves the
  // local example's permissions. No gallery preview is executable.
  const request = a.request;
  const course = await request("POST", "/api/local-courses", { title: "Reading" });
  const owner = "course:" + course.id;
  const space = async () => (await request("GET", "/api/spaces")).find((s) => s.spaceId === owner);
  assert.equal((await space()).courseId, course.id);
  const sub = join(root, "lecture.srt"),
    video = join(root, "lecture.mp4");
  await writeFile(sub, "1\n00:00:00,000 --> 00:00:01,000\nReading notes\n");
  execFileSync("ffmpeg", [
    "-v",
    "error",
    "-f",
    "lavfi",
    "-i",
    "color=black:size=160x120",
    "-i",
    sub,
    "-t",
    "2",
    "-c:v",
    "mpeg4",
    "-c:s",
    "mov_text",
    video,
  ]);
  assert.match(
    execFileSync("ffprobe", ["-v", "error", "-select_streams", "s", "-show_streams", video], { encoding: "utf8" }),
    /codec_type=subtitle/,
  );
  const lecture = await request(
    "POST",
    "/api/courses/" + course.id + "/local-videos?name=lecture.mp4",
    await readFile(video),
  );
  assert.ok(lecture.id);
  assert.equal((await space()).timelineMaterials.length, 1);
  await request("POST", "/api/canvases/" + encodeURIComponent(owner) + "/folder/file?path=reading.pdf", pdf);
  const material = await request("POST", "/api/attachments/reference", { target: owner, path: "reading.pdf" });
  assert.equal(material.source, "library");
  const selection = (
    await request("POST", "/api/attachments/preview", { ref: material, page: 1 })
  ).page.text.trim();
  assert.equal(selection, "folio-1");
  const canvas = await request("POST", "/api/canvases", { title: "Revision", pack_ids: [course.id] });
  await request("POST", "/api/attachments/place", { ref: material, target: canvas.id });
  const canvasPath = "/api/notebooks/" + canvas.id.slice(3) + "/canvas";
  const revision = await request("GET", canvasPath);
  console.log("✓ course space, subtitled video and referenced reading");
  await request("PUT", "/agent/plugins/third-party", { allow: true });
  const plugin = fileURLToPath(new URL("../agent/plugins/_examples/review-lab", import.meta.url));
  const preview = await request("POST", "/agent/plugins/install", { source: "path:" + plugin });
  assert.deepEqual(
    preview.manifest.permissions.map((p) => p.id),
    ["library.read", "library.write"],
  );
  assert.equal(
    (await request("POST", "/agent/plugins/install/confirm", { token: preview.token })).state,
    "enabled",
  );
  sid = undefined;
  await ask("Make a review card for selection: " + selection, { course_id: course.id });
  const pinned = await request("POST", "/api/plugin-actions", {
    pluginId: "review-lab",
    actionId: "pin",
    requestId: randomUUID(),
    viewId: "canvas-pin",
    args: { revision: revision.revision, lecture_id: lecture.id, x: 1200, y: 250 },
  });
  const batch = pinned.result.viewPatch.patch.canvas;
  assert.equal(batch.revision, revision.revision);
  const card = batch.objects[0];
  assert.match(card.content.text, /folio-1/);
  await request("PUT", canvasPath, {
    ...revision,
    version: Math.max(5, revision.version),
    plugin_objects: batch.objects,
    connections: [{ id: "link", from: revision.objects[0].id, to: card.id, label: "review" }],
  });
  assert.equal((await request("GET", canvasPath)).connections[0].to, card.id);
  console.log("✓ selected page text → Review Lab tool → connected canvas card");
  const cal = {
    kind: "ics",
    spaceId: owner,
    data: "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//Reading//EN\r\nBEGIN:VEVENT\r\nUID:exam\r\nDTSTART;TZID=Asia/Shanghai:20270101T110000\r\nSUMMARY:Review\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n",
  };
  const schedule = async (body) => request("POST", "/api/schedule/import", body);
  const review = await schedule(cal);
  assert.equal(review.changes[0].action, "add");
  await schedule({ ...cal, token: review.token });
  assert.equal((await schedule(cal)).changes[0].action, "skip");
  await ask("Revisit this source", { files: [material] });
  assert.match(JSON.stringify(calls.at(-1)), /folio-2/);
  assert.ok((await space()).conversations.includes(sid));
  await request("PUT", "/agent/plugins/review-lab", { enabled: false });
  const fallback = await request("GET", canvasPath);
  assert.deepEqual(fallback.plugin_objects[0].content, card.content);
  console.log("✓ calendar deduplication, course chat and readable disabled-plugin card");
} finally {
  for (const child of children)
    if (child.exitCode == null && child.signalCode == null) {
      const exit = once(child, "exit");
      child.kill("SIGINT");
      await exit;
    }
  model.closeAllConnections();
  model.close();
  await rm(root, { recursive: true, force: true });
}

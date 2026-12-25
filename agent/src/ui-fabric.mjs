import {createHash} from "node:crypto";

// Six lines kept in the system prompt. Only append examples for this turn.
export const UI_FABRIC = [
  "普通问答只用 Markdown，禁用 ui:*。教学时每轮至多两个围栏，首行 ui:类型，逐行写，可加 title: 标题。",
  "普通结构用 GFM 表格、列表和 Tier 0 提示框。流程图、状态机、算法演示用画布 svg/html 图卡，须有 propose 权限。",
  "ui:actions 仅 - ask: 提问、- seek: 01:20、- open_source: e1",
  "ui:formula 用 tex:、expr:；ui:plot 用 expr:、x: -5..5；调参 param a: 1 (0..2, 0.1)",
  "ui:check 用 q:、多行 a:（正确项前加 *）、why:；调用 create_quiz 或 create_canvas_quiz 后禁写 ui:check",
  "ui:ref 仅用本轮结果，kind: quiz id: 编号（或 timeline/plugin）。勿复述时间轴，保留证据标记。",
].join("\n");

const examples = [
  [/画图|绘图|画.{0,5}曲线|函数图[像象]|plot\b|graph the/iu, "plot\nexpr: sin(x)\nx: -5..5"],
  [/公式|调参|参数.{0,6}变化|formula\b/iu, "formula\nexpr: a^2\nparam a: 1 (0..3, 0.1)"],
  [/自测|快测|考考我|quiz me\b|self[- ]test/iu, "check\nq: $2+2$ 等于几？\na: 3 | *4"],
];

export function uiFabricHint(question = "") {
  return examples.filter(([pattern]) => pattern.test(question)).slice(0, 2)
    .map(([, body]) => "ui:" + body).join("\n\n");
}

export function uiFabricPrompt(question, prefs, kind) {
  if (kind === "task") return "";
  if (prefs?.plainReplies === true) return "\n只用简洁的标准 Markdown，禁用 ui:* 围栏。";
  const hint = uiFabricHint(question);
  return "\n" + UI_FABRIC + (hint ? "\n示例（省略围栏）：\n" + hint : "");
}

// A shorter backtick run inside an example cannot terminate its outer fence.
// An unfinished teaching fence still participates in quotation checks.
function mapFences(text, convert, prose = s => s) {
  const lines = text.split("\n");
  const out = [];
  for (let i = 0; i < lines.length; i++) {
    const start = i;
    const open = /^ {0,3}(`{3,}|~{3,})(.*)$/.exec(lines[i].replace(/\r$/, ""));
    if (!open || (open[1][0] === "`" && open[2].includes("`"))) {
      out.push(prose(lines[i]));
      continue;
    }
    const [, fence, info] = open;
    const kind = /^ui:(\S+)/.exec(info.trim())?.[1];
    for (i++; i < lines.length; i++) {
      const close = /^ {0,3}(`{3,}|~{3,})[ \t]*\r?$/.exec(lines[i]);
      if (close?.[1].startsWith(fence)) break;
    }
    out.push(convert(kind, lines.slice(start + 1, i).join("\n"), lines.slice(start, i + 1).join("\n"), info));
  }
  return out.join("\n");
}

export function quotationText(text) {
  return mapFences(text, (kind, body, _, info) => kind ? info + "\n" + body : "",
    line => line.replace(/`[^`\n]*`/g, ""));
}

// A source button can be the only use of an issued ID. It must never
// promote an example inside an ordinary code block to a citation.
export function fabricSourceIds(text) {
  const ids = new Set();
  if (!text.includes("open_source")) return ids;
  mapFences(text, (kind, body) => {
    if (kind === "actions") {
      for (const line of body.split("\n")) {
        const item = line.trim().replace(/^(?:[-*]|\d+[.)])\s+/, "");
        const action = /^open_source\s*[:：]\s*(\S+)/i.exec(item);
        if (!action) continue;
        const id = action[1].replace(/^\[\[e:|\]\]$/g, "");
        if (/^[\w-]{1,12}$/.test(id)) ids.add(id);
      }
    }
    return "";
  });
  return ids;
}

export function compactUiBlocks(text) {
  return mapFences(text, (kind, body, source, info) => {
    if (!kind) return source;
    const title = info.match(/\btitle\s*=\s*"([^"]+)"/)?.[1] ??
      body.match(/^[ \t]*title[ \t]*[:：][ \t]*(.+)$/im)?.[1] ?? kind;
    return `[已展示交互组件: ${title.trim().slice(0, 80)} (ui:${kind.slice(0, 32)})]`;
  });
}

// Only change the context sent to the model. Never edit stored chat or
// signed tool payloads. One turn can contain multiple tool round trips.
export function compactFabricHistory(messages) {
  let turns = 0, replied = false;
  const result = messages.slice();
  for (let i = result.length - 1; i >= 0; --i) {
    const m = messages[i];
    if (m.role === "user" && replied) {
      replied = false;
      turns++;
    }
    if (m.role !== "assistant") continue;
    replied = true;
    if (turns < 2) continue;
    const compact = value => typeof value === "string" && value.includes("ui:") ? compactUiBlocks(value) : value;
    const content = Array.isArray(m.content)
      ? m.content.map(part => part.type === "text" ? {...part,text:compact(part.text)} : part)
      : compact(m.content);
    result[i] = {...m, content};
  }
  return result;
}

export function validateFabricNote(text, evidenceIds = []) {
  if (typeof text !== "string" || text.length > 12000) throw Error("画布卡片正文过长或格式无效");
  for (const id of fabricSourceIds(text)) {
    if (!evidenceIds.includes(id)) throw Error("引用须使用本轮证据编号");
  }
  for (const [, id] of quotationText(text).matchAll(/\[\[e:([^\]\n]+)\]\]/g)) {
    if (!evidenceIds.includes(id)) throw Error("引用须使用本轮证据编号");
  }
}

// Reconstruct candidates from the bound, completed turn, never from an
// event-supplied fragment or a substring of user-edited Markdown.
const digest = value => createHash("sha256").update(value).digest("hex").slice(0,16);

export function matchesCanvasPaste(turn, text, pin = "") {
  const clean = value => value.replace(/\[\[(?:e|next):[^\]\n]*\]\]/g, "");
  const candidates = [], seen = new Map();
  let count = 0;
  const whole = mapFences(turn.answer, (kind, body, source, info) => {
    if (!kind) return source;
    count++;
    if (kind === "actions") return "";
    const hash = digest(clean(source).replaceAll("\r\n","\n").trim());
    const occurrence = seen.get(hash) ?? 0;
    seen.set(hash, occurrence + 1);
    const key = occurrence ? digest(hash + "/" + occurrence) : hash;
    if ((!pin || pin === key) && Buffer.byteLength(info.trim()) <= 4096 && count <= 4 && /^(steps|plot|formula|compare|cards|flow|check|ref)$/.test(kind) &&
        Buffer.byteLength(body) <= 4096 && body.split("\n").length <= 64) {
      const title = info.match(/\btitle\s*=\s*"([^"]*)"/)?.[1] ??
        body.match(/^[ \t]*title[ \t]*[:：][ \t]*(.*)$/im)?.[1] ?? "";
      const heading = [...(clean(title).trim() || turn.question || "").replace(/[\r\n]+/g, " ")].slice(0,60).join("");
      candidates.push(clean("# "+heading+"\n\n"+source.replace(/\r$/, "")));
    }
    return source;
  });
  return (!pin && text === clean(whole)) || candidates.includes(text);
}

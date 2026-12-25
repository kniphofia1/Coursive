import { conversationTree } from "./conversation-tree.mjs";

const WEEK = ["日", "一", "二", "三", "四", "五", "六"];

export function contextBlock(ctx) {
	const now = new Date();
	const today = `${now.toLocaleDateString("sv-SE")} 周${WEEK[now.getDay()]}`;
	const parts = Object.entries({ today, ...(ctx && typeof ctx === "object" ? ctx : {}) })
		.filter(([, v]) => v !== undefined && v !== null && v !== "")
		.map(([k, v]) => `${k}: ${v}`);
	return parts.length ? `<context>\n${parts.join("\n")}\n</context>\n\n` : "";
}

export function sessionStats(s) {
	try {
		const st = s.getSessionStats();
		const u = s.getContextUsage?.() ?? st.contextUsage;
		return {
			tokens: st.tokens,
			cost: st.cost,
			context: u ? { tokens: u.tokens, window: u.contextWindow, percent: u.percent } : null,
		};
	} catch {
		return null;
	}
}

export function messageView(m) {
	if (m.role === "user") {
		const t = (Array.isArray(m.content) ? m.content : [{ type: "text", text: m.content }])
			.filter((c) => c.type === "text")
			.map((c) => c.text)
			.join("");
		return { role: "user", text: t.replace(/^<context>[\s\S]*?<\/context>\n\n/, "") };
	}
	if (m.role === "assistant") {
		return {
			role: "assistant",
			blocks: (Array.isArray(m.content) ? m.content : [{ type: "text", text: m.content ?? "" }]).map((c) =>
				c.type === "text"
					? { type: "text", text: c.text }
					: c.type === "thinking"
						? { type: "thinking", text: c.thinking ?? "" }
						: { type: "tool", id: c.id, name: c.name, args: c.arguments },
			),
			model: m.model,
			usage: m.usage ? { input: m.usage.input, output: m.usage.output, cost: m.usage.cost?.total ?? 0 } : undefined,
			error: m.stopReason === "error" ? m.errorMessage : undefined,
		};
	}
	if (m.role === "toolResult") {
		return {
			role: "tool",
			id: m.toolCallId,
			name: m.toolName,
			error: !!m.isError,
			text: (m.content ?? []).filter((c) => c.type === "text").map((c) => c.text).join("").slice(0, 4000),
			details: m.details,
		};
	}
	return null;
}

export function branchState(session){
 const {path,activeLeafId}=conversationTree(session.sessionManager);
 return {path,activeLeafId};
}

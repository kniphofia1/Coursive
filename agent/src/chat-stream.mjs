// One request owns one prompt, from attachment hydration through the final checkpoint.
import { prepareFiles } from "./attachments.mjs";
import { beginTurn } from "./conversation-tree.mjs";
import { httpError, withResponseSignal } from "./http.mjs";
import { branchState, contextBlock, sessionStats } from "./session-view.mjs";

export function chatRoute(deps) {
	return (req, _params, res) => withResponseSignal(res, signal => prompt(req, res, signal, deps));
}

async function prompt(req, res, signal, deps) {
	const { body, openConversation, bot, live, sessions, pipeline, refreshPrompt } = deps;
	const { session_id, message, context, agent, course_id, model_choice, fork, expected, runId, files=[] } = await body(req);
	signal.throwIfAborted();
	if (typeof message !== "string" || !message.trim()) throw httpError(400, "消息为空");
	let conv;
	if (session_id) conv = await openConversation(session_id);
	else if (agent === "bot") {
		const sid = bot.state.session_id;
		conv = sid && (live.has(sid) || (await sessions.find(sid))) ? await openConversation(sid) : await openConversation(undefined, { kind: "bot" });
	} else if (course_id) conv = await openConversation(undefined, { kind: "course", course_id: String(course_id) });
	else conv = await openConversation(undefined, { kind: "chat" });
	signal.throwIfAborted();
	const s = conv.session;
	if (conv.busy) throw httpError(409, "这个对话正在回复中");
	conv.busy = true;
	conv.context = context ?? null;
	conv.calls = 0;
	conv.lastUser = message;
	try {
		const selected = await pipeline.currentModel();
		signal.throwIfAborted();
		if (!selected) throw httpError(409, "所选模型当前不可用，请检查对应服务的登录或重新选择模型。");
		if (model_choice && (model_choice.provider !== selected.provider || model_choice.model !== selected.id))
			throw httpError(409, "模型选择已改变，请重新确认后发送。");
		if (s.model?.provider !== selected.provider || s.model?.id !== selected.id)
			await s.setModel(selected);
		if (!Array.isArray(files) || (files.length && !runId)) throw httpError(400, "请重新发送附件。");
		conv.fileParts = await prepareFiles(files, selected, { signal });
		signal.throwIfAborted();
		await beginTurn(s, { fork, expected, runId, files });
		conv.replaying = !!fork;
		await refreshPrompt(conv);
		signal.throwIfAborted();
		await streamReply(conv, res, signal, deps);
	} finally {
		conv.fileParts = [];
		conv.replaying = false;
		conv.busy = false;
	}
}

async function streamReply(conv, res, signal, { sessions, pipeline, bot, consolidate }) {
	const { session: s, lastUser: message, context } = conv;
	res.writeHead(200, { "Content-Type": "text/event-stream", "Cache-Control": "no-cache", "X-Accel-Buffering": "no" });
	const emit = (type, data = {}) => !signal.aborted && res.write(`data: ${JSON.stringify({ type, ...data })}\n\n`);
	emit("start", { session_id: s.sessionId, kind: conv.kind, course_id: conv.course_id ?? null, model: s.model ? `${s.model.provider}/${s.model.id}` : null });
	let unsub, stopping;
	const stop = () => {
		stopping = s.abort().catch(() => console.error("无法停止当前回复"));
	};
	try {
		signal.throwIfAborted();
		unsub = s.subscribe(event => forward(event, emit));
		signal.addEventListener("abort", stop, { once: true });
		try {
			await s.prompt(contextBlock(context) + message.trim());
		} catch (error) {
			await sessions.save(s.sessionManager);
			throw error;
		}
		if (pipeline.prefs.autoTitle && !s.sessionManager?.getSessionName?.() && s.messages.length <= 4) {
			s.setSessionName(message.trim().replace(/\s+/g, " ").slice(0, 40));
		}
		await sessions.save(s.sessionManager);
		emit("done", { stats: sessionStats(s),...branchState(s) });
		if (!signal.aborted && (conv.kind === "bot" || bot.state.memory.learn_from_courses)) {
			consolidate().catch(() => console.error("无法更新对话记忆任务"));
		}
	} catch (error) {
		emit("error", { message: String(error?.message ?? error) });
	} finally {
		signal.removeEventListener("abort", stop);
		unsub?.();
		await stopping;
		res.end();
	}
}

function forward(ev, emit) {
	switch (ev.type) {
		case "message_update": {
			const e = ev.assistantMessageEvent;
			if (e.type === "text_delta") emit("text", { delta: e.delta });
			else if (e.type === "thinking_delta") emit("thinking", { delta: e.delta });
			else if (e.type === "text_start") emit("block", { kind: "text" });
			else if (e.type === "thinking_start") emit("block", { kind: "thinking" });
			else if (e.type === "toolcall_end") emit("tool_call", { id: e.toolCall.id, name: e.toolCall.name, args: e.toolCall.arguments });
			break;
		}
		case "tool_execution_start":
			emit("tool_start", { id: ev.toolCallId, name: ev.toolName, args: ev.args });
			break;
		case "tool_execution_end": {
			const r = ev.result ?? {};
			const t = (r.content ?? []).filter((c) => c.type === "text").map((c) => c.text).join("");
			emit("tool_end", { id: ev.toolCallId, name: ev.toolName, error: ev.isError, text: t.slice(0, 2000), details: r.details, ms: ev.durationMs });
			break;
		}
		case "message_end":
			if (ev.message.role === "assistant") {
				const m = ev.message;
				emit("message_end", {
					usage: m.usage ? { input: m.usage.input, output: m.usage.output, cost: m.usage.cost?.total ?? 0 } : null,
					error: m.stopReason === "error" ? m.errorMessage : null,
				});
			}
			break;
		case "auto_retry_start":
			emit("status", { retrying: true, text: `连接暂时失败，正在重试（${ev.attempt}/${ev.maxAttempts}）…` });
			break;
		case "compaction_start":
			emit("status", { text: "正在压缩上下文…" });
			break;
	}
}

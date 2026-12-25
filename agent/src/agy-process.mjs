// Process boundary shared by model discovery and headless turns.
import { execFile, spawn } from "node:child_process";
import { once } from "node:events";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { promisify } from "node:util";
import { providerEnv } from "./desk-assistants.mjs";

const exec = promisify(execFile);
const windows = process.platform === "win32";
const lineLimit = 1024 * 1024;
const streamLimit = 16 * lineLimit;

export class AgyLimitError extends Error {}

export const agySessionArgs = [
	"--sandbox",
	"--mode",
	"plan",
	"--disable-slash-commands",
	"--settings",
	JSON.stringify({
		enableTerminalSandbox: true,
		allowNonWorkspaceAccess: false,
		toolPermission: "strict",
		permissions: {
			deny: ["read_file", "write_file", "command", "unsandboxed", "read_url", "execute_url", "mcp"].map(
				(action) => action + "(*)",
			),
		},
	}),
];

async function readLines(input, accept) {
	let pieces = [],
		size = 0,
		total = 0;
	for await (const chunk of input) {
		total += chunk.length;
		if (total > streamLimit) throw new AgyLimitError();
		let offset = 0;
		while (offset < chunk.length) {
			const newline = chunk.indexOf(10, offset);
			const end = newline === -1 ? chunk.length : newline;
			size += end - offset;
			if (size > lineLimit) throw new AgyLimitError();
			pieces.push(chunk.subarray(offset, end));
			if (newline === -1) break;
			accept(Buffer.concat(pieces, size).toString("utf8"));
			pieces = [];
			size = 0;
			offset = end + 1;
		}
	}
	if (size) accept(Buffer.concat(pieces, size).toString("utf8"));
}

function signalGroup(pid, signal) {
	try {
		process.kill(-pid, signal);
		return true;
	} catch (error) {
		if (error.code !== "ESRCH") throw error;
		return false;
	}
}

// Darwin can reject a signal while the leader is exiting. Wait for its
// exit event, then probe the group before signalling any surviving children.
async function signalGroupAfterExit(child, signal) {
	try {
		return signalGroup(child.pid, signal);
	} catch (error) {
		if (process.platform !== "darwin" || error.code !== "EPERM") throw error;
		if (child.exitCode === null && child.signalCode === null) {
			// A real permission error must not leave a live leader waiting for input.
			child.kill("SIGKILL");
			await once(child, "exit", { signal: AbortSignal.timeout(2000) });
		}
		if (!signalGroup(child.pid, 0)) return false;
		return signal === 0 || signalGroup(child.pid, signal);
	}
}

async function stopTree(child) {
	if (!child.pid) return;
	if (windows) {
		const taskkill = join(process.env.SystemRoot, "System32", "taskkill.exe");
		await exec(taskkill, ["/PID", String(child.pid), "/T", "/F"], { windowsHide: true, timeout: 5000 }).catch(
			() => child.kill("SIGKILL"),
		);
		return;
	}
	if (!await signalGroupAfterExit(child, "SIGTERM")) return;
	for (let i = 0; i < 10; i++) {
		await delay(25);
		if (!await signalGroupAfterExit(child, 0)) return;
	}
	if (!await signalGroupAfterExit(child, "SIGKILL")) return;
	// The group can outlive a leader whose stdio has already closed.
	for (let i = 0; i < 80; i++) {
		if (!await signalGroupAfterExit(child, 0)) return;
		await delay(25);
	}
	throw new Error("CLI_CLEANUP");
}

export async function runAgy(binary, args, { env, signal, timeoutMs, input, onLine }) {
	signal?.throwIfAborted();
	const cwd = await mkdtemp(join(tmpdir(), "coursive-agy-"));
	let child, closed, stopping, timer, failure;
	const stop = (error) => {
		failure ??= error;
		if (!stopping) {
			stopping = stopTree(child);
			// The finalizer observes this promise after the stdin/stdout pumps settle.
			stopping.catch(() => {});
		}
	};
	const abort = () => stop(signal.reason);
	try {
		const options = {
			cwd,
			env: { ...providerEnv([], env), TERM: "dumb" },
			windowsHide: true,
			detached: !windows,
			stdio: ["pipe", "pipe", "pipe"],
		};
		signal?.throwIfAborted();
		child = spawn(binary, args, options);
		signal?.addEventListener("abort", abort, { once: true });
		let spawnError;
		child.once("error", (error) => {
			spawnError = error;
		});
		closed = new Promise((resolve) => child.once("close", resolve));
		timer = setTimeout(() => stop(new Error("CLI_TIMEOUT")), timeoutMs);
		timer.unref();
		let diagnostic = "";
		child.stderr.setEncoding("utf8").on("data", (chunk) => {
			diagnostic += chunk.slice(0, 4096 - diagnostic.length);
		});
		// A CLI may close stdin early and still send its final structured error.
		child.stdin.on("error", (error) => {
			if (error.code !== "EPIPE" && error.code !== "ECONNRESET") stop(error);
		});
		child.stdin.end(input);
		const reading = readLines(child.stdout, onLine).catch(stop);
		const [code] = await Promise.all([closed, reading]);
		if (failure) throw failure;
		if (spawnError || code !== 0) throw new Error(diagnostic || "CLI_EXIT");
	} finally {
		clearTimeout(timer);
		signal?.removeEventListener("abort", abort);
		try {
			// Reap descendants even if the group leader closed the pipe and exited first.
			if (child && (stopping || !windows || child.exitCode === null)) await (stopping ?? stopTree(child));
			await closed;
		} finally {
			await rm(cwd, { recursive: true, force: true, maxRetries: 3 });
		}
	}
}

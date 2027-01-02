// Every operation the product offers names one capability, an internal purpose
// or a reason that only the learner may do it (docs/specs/0061-capability-gateway.md).
//   node scripts/check-capabilities.mjs            check that nothing is unclassified
//   node scripts/check-capabilities.mjs --report   also list what assistants cannot do yet
import { readFile, readdir } from "node:fs/promises";
import { fileURLToPath } from "node:url";

import { publicTools, policy } from "../agent/src/tool-registry/index.mjs";

const root = new URL("../", import.meta.url);
const read = (path) => readFile(new URL(path, root), "utf8");
const sources = async (dir, keep) =>
	(await Promise.all((await readdir(new URL(dir, root), { recursive: true })).filter(keep).map((name) => read(dir + name)))).join("\n");
const matches = (text, pattern) => [...text.matchAll(pattern)].map((m) => m[1] ?? m[2]);
const TOOL = /\bname:\s*"([a-z]+(?:_[a-z]+)*)"|\btool\(\s*"([a-z]+(?:_[a-z]+)*)"/g;

const EFFECTS = ["read", "navigate", "reversible", "confirm", "human"];
const CHANGES = /^(POST|PUT|PATCH|DELETE) /;
const production = (name) => name.endsWith(".go") && !name.endsWith("_test.go");

async function daemonRoutes() {
	const server = await sources("daemon/internal/server/", production);
	const bootstrap = await sources("daemon/internal/bootstrap/", production);
	const registered = matches(server + bootstrap, /(?:\bh|HandleFunc|Handle)\("([A-Z]+ \/[^"\s]*)"/g);
	const canvas = [...server.matchAll(/\bregister\("([A-Z]+)", "([^"]+)"/g)].map((m) => `${m[1]} /api/canvases/{id}/${m[2]}`);
	return [...registered, ...canvas].filter((route) => CHANGES.test(route));
}

async function hostRoutes() {
	const host = await read("agent/src/host.mjs");
	return [...host.matchAll(/^route\(\s*"([A-Z]+)",\s*"([^"]+)"/gm)].map((m) => `${m[1]} ${m[2]}`).filter((route) => CHANGES.test(route));
}

const RESIDENT = ["tools.mjs", "operate.mjs", "course-files.mjs", "memory.mjs", "capabilities.mjs", "tool-discovery.mjs"];
const DRAWER = ["canvas-workspace.mjs", "canvas-drawer.mjs", "canvas-agent.mjs", "canvas-course-sources.mjs"];
const tools = async (files) => matches(await sources("agent/src/", (name) => files.includes(name)), TOOL);

async function canvasActions() {
	const dir = "app/lib/features/study_canvas/";
	const actions = matches(
		(await read(dir + "selection/canvas_actions.dart")) + (await read(dir + "selection/canvas_graph_actions.dart")), /\badd\(\s*'([^']+)'/g);
	const direct = matches(await sources(dir, (name) => name.endsWith(".dart")), /id: 'canvas\/([^']+)'|CanvasAction\(\s*'canvas\/([^']+)'/g);
	const modes = matches(await read(dir + "selection/canvas_actions.dart"), /\(StudyTool\.(\w+),/g);
	const plugin = matches(await read(dir + "selection/canvas_plugin_actions.dart"), /\bentry\(\s*'(\w+)'/g).map((verb) => verb + "-*");
	// An interpolated part stands for any value.
	return [...actions, ...direct, ...modes, ...plugin]
		.map((name) => "canvas/" + name.replace(/\$\{[^}]*(?:\}|$)|\$\w+/g, "*"))
		.filter((name) => !name.startsWith("canvas/*"));
}

export async function audit() {
	const registry = JSON.parse(await read("agent/src/tool-registry/capabilities.json"));
	const errors = [];
	const seen = new Set();
	for (const { id, title, effect, where } of registry.capabilities) {
		if (!/^[a-z]+\.[a-z_]+$/.test(id) || seen.has(id)) errors.push(`${id}: invalid or repeated ID`);
		seen.add(id);
		if (!title || !EFFECTS.includes(effect)) errors.push(`${id}: missing title or unknown effect`);
		if ((effect === "human") !== Boolean(where)) errors.push(`${id}: learner-only capabilities, and no others, say where to find them`);
	}
	const compare = (kind, existing, internal = {}) => {
		const claimed = new Map();
		for (const capability of registry.capabilities) {
			for (const name of capability[kind] ?? []) claimed.set(name, [...(claimed.get(name) ?? []), capability]);
		}
		for (const name of new Set(existing)) {
			if (!claimed.has(name) && !internal[name]) errors.push(`${name}: not classified (${kind})`);
			if (claimed.has(name) && internal[name]) errors.push(`${name}: both a capability and internal`);
		}
		for (const name of [...claimed.keys(), ...Object.keys(internal)]) {
			if (!existing.includes(name)) errors.push(`${name}: classified but absent (${kind})`);
		}
		return claimed;
	};
	compare("routes", await daemonRoutes(), registry.internal.routes);
	compare("host", await hostRoutes(), registry.internal.host);
	compare("actions", await canvasActions());
	const resident = compare("assistant", await tools(RESIDENT));
	const drawer = compare("drawer", await tools(DRAWER));
	const external = compare("external", publicTools.map((tool) => tool.name));
	for (const [name, owners] of [...resident, ...drawer, ...external]) {
		if (owners.some((capability) => capability.effect === "human")) errors.push(`${name}: a tool cannot do what only the learner may`);
	}
	for (const [name, owners] of external) {
		if (policy[name].receipt && owners.every((capability) => capability.effect === "read")) {
			errors.push(`${name}: stores a receipt but claims to read only`);
		}
	}
	return { registry, errors };
}

function report({ capabilities }) {
	const open = capabilities.filter((capability) => capability.effect !== "human");
	const missing = (surface) => open.filter((capability) =>
		!capability[surface] && !(surface === "external" && (capability.op || capability.daemon)));
	console.log(`${capabilities.length} capabilities, ${capabilities.length - open.length} for the learner only`);
	for (const [surface, label] of [["assistant", "resident assistant"], ["external", "external assistants"]]) {
		const gaps = missing(surface);
		console.log(`\n${label}: ${open.length - gaps.length} of ${open.length}. Missing:`);
		for (const { id, title } of gaps) console.log(`  ${id.padEnd(24)} ${title}`);
	}
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
	const { registry, errors } = await audit();
	for (const error of errors) console.error("check-capabilities: " + error);
	if (errors.length) process.exit(1);
	console.log(`Capabilities verified: ${registry.capabilities.length} definitions cover every tool, changing route and canvas action.`);
	if (process.argv.includes("--report")) report(registry);
}

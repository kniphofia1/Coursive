#!/usr/bin/env node
import { cp, mkdir, readFile, rm, writeFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { join, resolve } from "node:path";
import { main as validate, UsageError } from "./validate-plugin.mjs";

const usage = `node agent/scripts/plugin.mjs init <id> [new-directory]
  validate <directory> [--host x.y.z] [--json]
  sim <directory> [--cases file] [--json]
  pack <directory> --out <output-directory> [--json]`;

async function init([id, folder, ...extra]) {
	if (!/^[a-z][a-z0-9-]{1,31}$/.test(id ?? "") || extra.length) throw new UsageError(usage);
	const dest = resolve(folder ?? id);
	await mkdir(dest);
	try {
		await cp(fileURLToPath(new URL("../plugins/_template/", import.meta.url)), dest, { recursive: true, force: false });
		const path = join(dest, "package.json");
		const pkg = JSON.parse(await readFile(path, "utf8"));
		pkg.name = "coursive-plugin-" + id;
		pkg.coursive.id = id;
		pkg.coursive.api = "^3.1.0";
		pkg.coursive.title = id.slice(0, 16);
		await writeFile(path, JSON.stringify(pkg, null, "\t") + "\n");
		return await validate([dest, "--files"]);
	} catch (e) {
		await rm(dest, { force: true, recursive: true });
		throw e;
	}
}

async function main([command, ...args]) {
	switch (command) {
		case "init": return init(args);
		case "validate": return validate([...args, "--files"]);
		case "pack": {
			const i = args.indexOf("--out");
			if (i < 1 || !args[i + 1] || args[i + 1].startsWith("-")) throw new UsageError(usage);
			args[i] = "--pack";
			return (await import("./plugin-sim.mjs")).main(args);
		}
		case "sim": return (await import("./plugin-sim.mjs")).main(args);
		case "-h": case "--help": console.log(usage); return 0;
		default: throw new UsageError(usage);
	}
}

main(process.argv.slice(2)).then(code => { process.exitCode = code; }, e => {
	console.error(e.message);
	process.exitCode = e instanceof UsageError ? 2 : 1;
});

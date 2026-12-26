import { copyFile, mkdir, readFile, writeFile } from "node:fs/promises";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

export async function packageAntigravity(destination) {
  const root = fileURLToPath(new URL("../", import.meta.url));
  const source = join(root, "antigravity");
  // Use a fresh destination and an allowlist. Local settings, other plugins
  // and files left by an older build must never follow the portable plugin.
  await mkdir(destination);
  const copy = async (from, relative) => {
    const file = join(destination, relative);
    await mkdir(dirname(file), { recursive: true });
    await copyFile(from, file);
  };
  for (const path of [
    "mcp_config.json", "README.md", "rules/AGENTS.md", "scripts/bridge.mjs",
    "skills/coursive-canvas/SKILL.md", "skills/coursive-4layer-review/SKILL.md",
  ]) {
    await copy(join(source, path), path);
  }
  await copy(join(root, "../LICENSE"), "LICENSE");
  await copy(join(root, "src/tool-registry/propose.json"), "scripts/tool-registry/propose.json");
  const logo = "assets/logo.png";
  await copy(join(root, "../assets/brand/logo/coursive-rounded-128.png"), logo);
  const manifest = JSON.parse(await readFile(join(source, "plugin.json"), "utf8"));
  await writeFile(join(destination, "plugin.json"), JSON.stringify({ ...manifest, logo }, null, 2) + "\n");
  for (const name of [
    "desk-mcp", "desk-modules", "desk-tools", "desk-guidance", "desk-app", "desk-connection", "widget-proposal",
    "tool-registry/index", "tool-registry/app", "tool-registry/scoped",
  ]) {
    await copy(join(root, "src", name + ".mjs"), "scripts/" + name + ".mjs");
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  if (!process.argv[2]) throw Error("Choose a fresh output directory");
  await packageAntigravity(resolve(process.argv[2]));
}

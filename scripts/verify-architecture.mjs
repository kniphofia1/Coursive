// Product gates extend the manifest-driven runner without patching its engine.
import { spawnSync } from "node:child_process";

for (const [program, ...args] of [
  ["go", "run", "./scripts/architecture/imports.go"],
  [process.execPath, "--experimental-vm-modules", "agent/scripts/check-imports.mjs"],
  [process.execPath, "scripts/architecture/invariants.mjs"],
  [process.execPath, "scripts/check-api-contracts.mjs"],
]) {
  const { error, status } = spawnSync(program, args, { stdio: "inherit" });
  if (error) throw error;
  if (status !== 0) process.exit(status ?? 1);
}

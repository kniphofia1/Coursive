import { fileURLToPath } from "node:url";
export { SLOT_TARGETS } from "./plugin-manifest.mjs";
export { HOST_API_VERSION, PERMISSIONS, CATEGORIES, SURFACES, daemonRoute } from "./plugins/policy.mjs";
export { compareVersions, validateSettingsSchema, applySettings, validateManifest, publicManifest } from "./plugins/manifest.mjs";
export { webIndex } from "./plugins/assets.mjs";
export { PluginHost } from "./plugins/host.mjs";
export const bundledPluginsDir = fileURLToPath(new URL("../plugins/", import.meta.url));

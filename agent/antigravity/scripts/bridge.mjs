#!/usr/bin/env node
// A packaged plugin carries the dependency-free modules next to this script.
// In a checkout use the same source files as the built-in desk client.
import { existsSync } from "node:fs";
const entry = new URL("./desk-mcp.mjs", import.meta.url);
await import(existsSync(entry) ? entry.href : new URL("../../src/desk-mcp.mjs", import.meta.url).href);

# Coursive for Antigravity

Use the Coursive desktop app and Node.js 24+ (or 22.x from 22.15.0+, or 23.5.0+). Stdio initialization and tool discovery work with the app closed. Local reads and writes require an active grant.

From the agent directory run `node scripts/package-antigravity.mjs /path/to/new-directory`, then `agy plugin validate /path/to/new-directory --strict`. Select the resulting directory as the plugin. It includes the same desk modules as the app and needs no saved credentials.

Try asking for a cited canvas outline or a four-layer review of a lecture. The skills distinguish discovery from evidence and drafts from accepted writes.

The bundle follows the [Antigravity plugin format](https://antigravity.google/docs/build-plugins/).

## Troubleshooting

- **The MCP server exits immediately.** Check `node --version`. `desk-modules.mjs` imports [`registerHooks`](https://nodejs.org/api/module.html#moduleregisterhooksoptions) from `node:module`. Older Node.js versions lack this export.
- **MCP Servers cannot start `node` on macOS.** GUI apps may lack Homebrew or nvm directories in their `PATH`. Run `command -v node` in Terminal and set `"command"` for `coursive` in the plugin’s `mcp_config.json` to that absolute path, such as `"/opt/homebrew/bin/node"`. For a [globally configured server](https://antigravity.google/docs/mcp/), edit `~/.gemini/config/mcp_config.json`.

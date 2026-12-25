# Plugin marketplace and mirrors

Artifact-Version: 1
Status: Approved

Approved by the maintainer on 2026-11-06 with the questions below resolved ([migration](../migration.md)).

## Intent

Plugins are how Coursive grows: assistant tools and skills, views, actions, and now content sources ([source-provider plugins](0024-source-provider-plugins.md)). Today the plugin store lives in the assistant host, so nothing can be installed until the Node.js runtime exists. Catalogs are plain JSON fetched straight from GitHub, which is slow or unreachable on many networks.

Outcome:

- One plugin store, owned by the daemon, that installs every contribution kind.
- A marketplace fed by a signed index from [coursive-plugins](https://github.com/WALKERKILLER/coursive-plugins).
- Downloads through several GitHub mirrors, with a speed test that picks the fastest one. A mirror can make a download faster but can never change its content.

Scope:

- Plugin store ownership and the manifest.
- The index format and its signature.
- Mirrors, the speed test and download fallback.
- The market and mirror UI.

Non-goals:

- Paid plugins or accounts.
- Automatic updates without the user's consent.
- Plugin sandboxing beyond the permission model.
- Hosting a mirror.

Constraints:

- GET requests only toward mirrors, with no credentials, cookies or tokens.
- Every artifact is verified before it is unpacked.

Comparable designs reviewed:

- LobeHub's plugin index: a single `index.json` with a schema version and per-plugin manifest URLs, validated in CI.
- Obsidian's community list: a JSON list in a central repository, files taken from GitHub releases whose tag equals the manifest version, compatibility in `versions.json`.
- MCP Bundles: a zip with a `manifest.json`, one-click install into a per-extension directory, optional signatures.
- Raycast: assistant tool calls ask for approval by default.

The links are listed under Sources.

## Contract

### Store

- The daemon owns plugin state (`plugins.json`, mode 0600), installs, consent, enablement and settings. The app and the assistant host read it through the daemon API.
- Each contribution runs in its owner's runtime:
  - agent tools, skills and hooks in the assistant host, which loads the enabled agent plugins the daemon lists;
  - sources in the daemon;
  - views and actions are rendered by the app.
- A plugin whose contributions need a missing runtime installs normally and shows 「需要先安装助手运行环境」 on those contributions.
- Manifest: the `coursive` key in `package.json`. It keeps the current plugin fields and permissions, adds `contributes.sources` and the `source` permission, and sets `engine` against plugin API 2.0.0. Version 1 manifests are not loaded.

### Index

`index.json` is published from coursive-plugins with a detached signature `index.json.sig` (Ed25519, minisign format):

```json
{
  "schemaVersion": 1,
  "generatedAt": "2026-11-06T00:00:00Z",
  "plugins": [{
    "id": "mindmap",
    "title": "Mind map",
    "summary": "Turn a lecture outline into an interactive mind map",
    "icon": "account_tree",
    "author": "WALKERKILLER",
    "homepage": "https://github.com/WALKERKILLER/coursive-plugins/tree/main/plugins/mindmap",
    "categories": ["visualize"],
    "kinds": ["agent", "views"],
    "official": true,
    "versions": [{
      "version": "1.0.0",
      "engine": "^2.0.0",
      "published": "2026-11-06",
      "artifacts": [{
        "platform": "any",
        "url": "https://github.com/WALKERKILLER/coursive-plugins/releases/download/mindmap-v1.0.0/mindmap-1.0.0.tgz",
        "sha256": "<64 hex>",
        "size": 18342
      }]
    }]
  }]
}
```

- `icon` is optional: the manifest's Material Symbols name, or its image as a base64 `data:image/png`, `image/webp` or `image/svg+xml` URL of at most 256 KiB, so the signed index covers it and the market shows it before anything is downloaded. Any other value is ignored.
- `platform` is `any` or one of the source executable keys. An install picks the newest version whose `engine` matches and whose artifacts cover this device.
- Artifact URLs point at `github.com` releases or `raw.githubusercontent.com`. Any other host is refused unless it comes from a user-added catalog.
- The official index and its signature are read from the `index` branch of coursive-plugins, which its publish workflow writes after every merge: `https://raw.githubusercontent.com/WALKERKILLER/coursive-plugins/index/index.json` and `index.json.sig`. The minisign `Ed` algorithm (Ed25519 over the file) is used, and the trusted comment is checked with the global signature.
- The app pins the index public keys. An index whose signature fails is ignored, and the last verified copy (kept up to 30 days) is shown with 「无法验证插件目录」. When the index cannot be fetched, that copy is shown with 「无法更新插件目录」. A verified index older than the copy (by `generatedAt`) does not replace it.
- `COURSIVE_PLUGIN_INDEX`, a development override, names a local unsigned `index.json` whose artifact URLs may be relative to it. A remote index's relative URLs are refused.
- User-added catalogs (HTTPS URL or `owner/repo`) use the same format without a signature. Their plugins are marked third-party and installable only with 允许第三方插件 on.

### Mirrors

- A mirror is `{id, name, template, kinds}`:
  - `template` must be HTTPS and contain `{url}`, the full GitHub URL, or `{path}`, the URL without its scheme and host;
  - a mirror for raw files only may instead use `{owner}`, `{repo}`, `{ref}` and `{file}` from a `raw.githubusercontent.com` URL (jsDelivr's shape);
  - `kinds` is a subset of `raw`, `release` and `archive`.
- The built-in list is the mirror list published in coursive-plugins, signed like the index, plus `direct` (no rewrite). Users can add, disable and reorder mirrors in 插件 → 下载线路.
- Speed test (「测速」, on first use, and when the cached result is older than 24 h):
  - fetch the probe file `probe-256k.bin` through every enabled mirror, four at a time;
  - each probe has a 6 s deadline and stops after 256 KiB;
  - the score is the time to the full probe with the SHA-256 checked. A failure, a timeout or a hash mismatch puts the mirror last for this result.
- Selection is 自动 (best score first) or one mirror chosen by the user. Each download tries the selected order and falls back to the next mirror on a network error, an HTTP error or a hash mismatch, ending with `direct`.
- Results show each mirror's latency and throughput, the time of the test, and which one is in use.

### Install

1. Resolve the version and artifact.
2. Download through the mirror order into a staging directory, verify `size` and `sha256`, and unpack, refusing absolute paths, `..` and links that escape.
3. Validate the manifest against the index entry (`id`, `version`).
4. Show consent: permissions, hosts, kinds, publisher and source.
5. Move the plugin into place and record it.

Updates show the new version and any added permissions, and wait for the user. Uninstall removes the package, its storage and its vault entries.

### Installation and runtime identity

A failed remote signature check blocks v3 staging even if a cached catalog remains visible. The daemon supplies the signed package file hashes. The host verifies the full regular-file set at preview and confirmation, records the installed hashes and checks them before loading code. A changed executable or missing record requires reinstallation. Only a verified copy matching the saved installation can restore an interrupted replacement.

For every supported manifest version, expanding a permission, host or command list requires separate confirmation. The runtime checks both the declaration and the approved scope. Installation refuses downgrades. Activation failure during an upgrade restores the previous files, grants and settings. External side effects of trusted code can persist.

## Plan

1. Daemon:
   - plugin store and state migration from the assistant host;
   - index fetch and signature check;
   - mirror list, speed test and download fallback;
   - install pipeline;
   - routes under `/api/plugins`.
2. Assistant host: load enabled agent plugins from the daemon's list; remove its own install and catalog code.
3. App:
   - market (browse, search, categories, detail);
   - consent and updates;
   - 下载线路 page with 测速.
4. coursive-plugins:
   - index and mirror schemas, validator and CI;
   - signing in the release workflow;
   - the probe file in a `probe` release.

## Verification

- Daemon tests with an `httptest` server standing in for GitHub and three mirrors:
  - ranking by speed;
  - fallback on error and on a tampered artifact;
  - no `Authorization` or `Cookie` header on any mirror request;
  - a bad index signature;
  - unpack escapes;
  - engine and platform selection.
- Assistant-host tests: only enabled agent plugins from the daemon list load.
- Widget tests: market list and detail, consent showing permissions and hosts, the 下载线路 page with results and manual selection.
- The coursive-plugins CI rejects an index entry whose artifact hash does not match the release asset.

## Evidence

- Implemented so far: the official index fetched and verified against the pinned key, with the last verified copy cached for 30 days and the 「无法验证插件目录」 and 「无法更新插件目录」 notes (tested in [index_test.go](../../daemon/internal/sources/index_test.go), including a signature written by coursive-plugins' `scripts/minisign.mjs`); a local index from `COURSIVE_PLUGIN_INDEX`; version, engine and platform selection, size and SHA-256 checks, refused unpack escapes and links, and install and uninstall of source plugins; tested in [market_test.go](../../daemon/internal/sources/market_test.go) and [icon_test.go](../../daemon/internal/sources/icon_test.go), with the app side in [source_market_test.dart](../../app/test/source_market_test.dart).
- Mirrors, in [mirrors.go](../../daemon/internal/sources/mirrors.go) and tested in [mirrors_test.go](../../daemon/internal/sources/mirrors_test.go): the index, its signature and artifacts go through the route order with fallback on a network error, an HTTP error, a bad signature or a hash mismatch; 自动 runs the speed test on first use and after 24 h; mirrors the user adds are checked before they are saved; no credentials reach a mirror. Routes: `GET`/`PUT /api/sources/market/mirrors` (`{mode, custom}`, kept in the `sources.mirrors` setting) and `POST /api/sources/market/mirrors/test`. Both clients have the 下载线路 page (插件 → 来源 → 下载线路…, and 换线路 beside a failed or stale index); the Flutter page is tested in [source_mirrors_test.dart](../../app/test/source_mirrors_test.dart).
- Interim until coursive-plugins publishes them signed: the built-in list is direct plus the mirrors of coursive-plugins' `mirrors.json`, shipped with the daemon; the probe is the signed index and its signature, scored by the time to both with the signature checked, instead of `probe-256k.bin`. `direct` is ranked by its result like any mirror rather than kept last.
- Plugins of the index that run in the assistant host (agent, skills, views, actions; official or community), in [agent_index.go](../../daemon/internal/sources/agent_index.go) and tested in [agent_index_test.go](../../daemon/internal/sources/agent_index_test.go): `GET /api/plugins/index` lists them with the versions that ship one `any` package; `POST /api/plugins/index/{plugin}/stage` downloads one version along the routes, checks size, SHA-256 and the package's id and version, and unpacks it for the host, which copies it and drops it with `DELETE /api/plugins/index/staged/{token}`. The host lists the newest version its plugin API supports as the source `index:<id>@<version>` beside the official catalog; community entries are reviewed before they enter the signed index, so they install without 允许第三方插件 and show 社区插件 on the consent sheet (tested in [plugins.test.mjs](../../agent/src/plugins.test.mjs)). The host still keeps their install state until the daemon owns the store.
- The stage routes, like the session-scope and task-index writes, take the key the daemon gives the supervised assistant host (`X-Coursive-Host-Key`), which the processes its tools start do not inherit.
- Pending: the signed mirror list and the probe release, disabling and reordering mirrors, and the daemon-owned store for agent plugins.

## Resolved questions

1. The index and mirror-list signing key is a GitHub Actions secret in coursive-plugins, created by the maintainer; only the publish workflow reads it.
2. The app refreshes the built-in mirror list from the signed list at run time and falls back to the list it shipped with.

## Sources

- LobeHub plugin index — https://github.com/lobehub/lobe-chat-plugins (accessed 2026-11-06)
- Obsidian community plugin releases and submission — https://github.com/obsidianmd/obsidian-releases and https://docs.obsidian.md/Plugins/Releasing/Submit+your+plugin (accessed 2026-11-06)
- MCP Bundles format and CLI — https://github.com/modelcontextprotocol/mcpb and https://blog.modelcontextprotocol.io/posts/2025-11-20-adopting-mcpb/ (accessed 2026-11-06)
- Raycast AI tool approval — https://aiagents.wiki/agents/raycast-ai (accessed 2026-11-06)
- GitHub mirror availability tests — https://zachthinking.github.io/posts/github-proxy-mirror/ and https://www.chonglangbiji.com/security/github-release-download-mirror-speed-comparison-may-2026/ (accessed 2026-11-06)

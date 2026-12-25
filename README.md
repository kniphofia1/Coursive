<a id="readme-top"></a>

<div align="right">
<strong>English</strong> | <a href="README.zh-CN.md">简体中文</a>
</div>

<div align="center">

<h1>Coursive</h1>

<p><strong>A local-first personal study workspace organized into spaces</strong><br />
<sub>Bring documents, media and handwriting onto one canvas with reversible assistant actions and plugins</sub></p>

<p>
<a href="https://github.com/WALKERKILLER/Coursive/stargazers"><img height="22" src="https://m3-markdown-badges.vercel.app/stars/3/3/WALKERKILLER/Coursive" alt="Stars" /></a>
&nbsp;
<a href="https://flutter.dev"><img height="22" src="https://ziadoua.github.io/m3-Markdown-Badges/badges/Flutter/flutter3.svg" alt="Flutter" /></a>
&nbsp;
<a href="https://go.dev"><img height="22" src="https://ziadoua.github.io/m3-Markdown-Badges/badges/Go/go3.svg" alt="Go" /></a>
&nbsp;
<a href="https://nodejs.org"><img height="22" src="https://ziadoua.github.io/m3-Markdown-Badges/badges/NodeJS/nodejs3.svg" alt="Node.js" /></a>
&nbsp;
<a href="LICENSE"><img height="22" src=".github/badges/licence-agplv3.svg" alt="AGPL-3.0" /></a>
</p>

<p>
<img height="22" src="https://ziadoua.github.io/m3-Markdown-Badges/badges/Linux/linux3.svg" alt="Linux" />
&nbsp;
<img height="22" src="https://ziadoua.github.io/m3-Markdown-Badges/badges/Windows/windows3.svg" alt="Windows" />
&nbsp;
<img height="22" src="https://ziadoua.github.io/m3-Markdown-Badges/badges/macOS/macos3.svg" alt="macOS" />
&nbsp;
<img height="22" src="https://ziadoua.github.io/m3-Markdown-Badges/badges/Android/android3.svg" alt="Android" />
</p>

<a href="assets/brand/social/coursive-social-1280x640.png?v=3604f8dd">
<img src="assets/brand/social/coursive-social-1280x640.png?v=3604f8dd" alt="Coursive Preview" width="92%" />
</a>

<p>
<sub><em>Visit the <a href="https://co.ryusel.com/">Website</a> · Read the <a href="docs/overview.md">Docs</a> · Browse the <a href="https://github.com/WALKERKILLER/coursive-plugins">Plugins</a> · Join the <a href="https://github.com/WALKERKILLER/Coursive/discussions">Discussions</a></em></sub>
</p>
<br />

</div>

## Start with one document

Open Coursive and import a PDF, handout, vocabulary list, audio file or video. You can also start on a blank canvas. No course, account or model setup is required. Personal Space holds your materials, canvases and conversations by default. The name Coursive joins *course* and *cursive*.

- **Spaces** keep related work together. A course adds a timetable, teaching weeks, sessions and optional platform links. Start empty or with a document. Opting into sessions groups each video with its subtitles, slides and default canvas on a timeline.
- **Canvas cards** connect excerpts, images, handwriting and review prompts to their sources. Follow a link back to a passage or timestamp. A disabled plugin leaves its saved content readable and exportable.
- **The assistant** works across the app and inside a canvas after you connect a model. Paste files, inspect context and tool steps, or stop a reply. Edit a question or regenerate an answer and switch back to the original branch. Switching leaves completed actions intact. Undo supported actions through their receipts.
- **Files and privacy** stay under your control. Chat attachments remain outside the materials browser until you save a copy or place a card. Sync is optional. Chat files over 20 MiB stay on this device. Cloud models receive the content you send to the selected provider.
- **Schedule** supports manual events, .ics import and course assignments. Review changed dates, cancellations and note conflicts before applying changes. Dates proposed by the assistant need confirmation.
- **The offline plugin gallery** under Sources covers eight types, including assistant workflows (Skills), cards, views, selection actions, sources, compute services, automation and connectors. Examples cannot install code. Installation depends on the platform, package verification and your consent. Generic previews illustrate course assignments, lecture recordings, video captions and reading list sync. Real integrations come from external catalogs. Android compatibility depends on the installed runtime.

Read the [product philosophy](docs/product-philosophy.md) and [documentation guide](docs/overview.md). The task center shows download, transcription, OCR and sync activity. Manage scheduled work under Automation in Settings.

## Installation

### Download

The [website](https://co.ryusel.com/) offers the right package for your system and picks the fastest download route. Every release and pre-release also has its packages on [Releases](https://github.com/WALKERKILLER/Coursive/releases), and the `latest` release keeps copies of the current ones under fixed names, such as `releases/download/latest/coursive-windows-x64-setup.exe` ([release policy](docs/release-policy.md#the-latest-channel)).

- **Linux**: AppImage, deb, rpm, Arch package and tarball, for x64 and arm64. Installing a deb, rpm or Arch package registers the `coursive-app://` handler through its desktop entry. A plain tarball or an AppImage without desktop integration requires manual registration.
- **Windows**: installer and portable zip.
- **macOS**: dmg and zip. The app is not notarized: the first time, right-click it and choose Open.
- **Android**: one APK per ABI (arm64-v8a, x86_64).
- **iPadOS** has a separate experimental [IPA build](.github/workflows/ios-ipa.yml) using an embedded host and system file picker. Desktop native plugins cannot run directly. No general iPhone or browser release is provided.

### From Source

```bash
git clone https://github.com/WALKERKILLER/Coursive.git
cd Coursive
# Linux: needs Go 1.27, Node.js 22+, Flutter 3.47.7, ffmpeg and the GTK 3 and libmpv headers
(cd daemon && go build -trimpath -o bin/coursive-daemon ./cmd/coursive-daemon)
(cd agent && npm ci)
(cd app && flutter build linux --release)
./app/build/linux/x64/release/bundle/coursive
```

Toolchains, the other platforms and the test commands are in [docs/development.md](docs/development.md) and [AGENTS.md](AGENTS.md#commands). The website builds with `cd site && npm ci && npm run build`.

## Directory Structure

```text
Coursive/
├── .agents/skills/     # review, decision and governance workflows for contributors and agents
├── .github/            # CI, issue and pull request templates
├── .repo-seed/         # governance manifest
├── agent/              # assistant host (Node.js)
├── app/                # Flutter app for desktop, Android and iPadOS
├── assets/brand/       # logo master and every exported icon
├── daemon/             # local daemon (Go): library, jobs, vault, plugins and sources
├── docs/
│   ├── decisions/      # architecture and process decisions (MADR)
│   ├── postmortems/    # incident write-ups linked to guardrails
│   └── specs/          # change contracts: Draft → Approved → Implemented
├── scripts/            # governance gates, release scripts and the brand export script
└── site/               # website (Astro), published to GitHub Pages
```

[docs/architecture.md](docs/architecture.md) shows how the app, the daemon and the assistant host fit together.

## Plugins, models and sign-in

Local study requires no account. Check compatibility and permissions in Discover before connecting a course platform. [Source plugins](docs/specs/0024-source-provider-plugins.md) handle external course access. Removing a plugin leaves imported materials intact. The daemon encrypts source credentials at rest.

The [plugin repository](https://github.com/WALKERKILLER/coursive-plugins) maintains packages, the signed index and mirrors. Discovery distinguishes bundled plugins, signed listings, offline examples and additional third-party catalogs. [Installation verification](docs/specs/0025-plugin-marketplace.md) is independent of mirror choice.

Model settings group access by provider. OpenAI supports account subscription and API key access. You choose the billing method. An expired subscription cannot silently switch to a paid key. Other providers show only supported methods.

## Contributing

Read [CONTRIBUTING.md](CONTRIBUTING.md) and [AGENTS.md](AGENTS.md) first; human and AI contributors follow the same rules, and every commit runs `node scripts/run-gates.mjs`. Plugin authors start in [coursive-plugins](https://github.com/WALKERKILLER/coursive-plugins).

## Community

**Feedback:**

- Report bugs and suggest features in [Issues](https://github.com/WALKERKILLER/Coursive/issues/new/choose).
- Ask questions and share setups in [Discussions](https://github.com/WALKERKILLER/Coursive/discussions).
- Report vulnerabilities privately as described in [SECURITY.md](SECURITY.md).

**Thanks:**

- Everyone whose commits travel with the migrated history.

**Built With:**

- [Flutter](https://flutter.dev), [Go](https://go.dev) and [Node.js](https://nodejs.org).
- [Pi](https://github.com/earendil-works/pi) for the assistant runtime and [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) for local speech recognition.

## License

Coursive is released under the [GNU Affero General Public License, version 3 only](LICENSE) (`AGPL-3.0-only`).

For commercial use or proprietary distribution outside AGPLv3, a separate commercial license is available via `walker_killer@163.com`.

By submitting a contribution, you grant the maintainers a perpetual, worldwide, non-exclusive, royalty-free, irrevocable license to use, relicense, and distribute your contribution under dual licensing terms and across platforms including the App Store.

---

<div align="right">
<a href="#readme-top">↑ Back to top</a>
</div>

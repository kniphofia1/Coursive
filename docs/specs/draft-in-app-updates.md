# In-app updates

Artifact-Version: 1
Status: Draft

## Intent

Coursive is published as GitHub releases. Until now 关于 could only say a newer version exists and open its page, and GitHub's download host is slow or unreachable for many students. The app should fetch and install its own update, on a channel the user picks, through the GitHub mirrors it already ships for plugins.

Scope: release discovery on 正式版 and 测试版, a speed test of the mirrors against the installer itself, a verified download, the hand-over to each platform's installer, and a quiet daily check. Non-goals: delta updates, background installs without the user, iOS (no sideload channel), and Linux packages a package manager owns (`.deb`, `.rpm`, Arch, `.tar.gz`).

Constraints: a mirror can make a download faster but never change it; release metadata comes from GitHub's API only; no new dependency. The flow follows YourTJ-Hub's mobile updater (GPL-3.0) as a design reference only; no code is copied.

## Contract

- Releases: `GET https://api.github.com/repos/WALKERKILLER/Coursive/releases?per_page=30`. A release counts when it is published, tagged `v<semver>` and newer than the running version (daemon's `/api/health` `version`); on 正式版 pre-releases are skipped. The channel is stored on the device (`update.channel`); until chosen it follows the running version: a pre-release runs on 测试版.
- Installers: an asset counts only when its `browser_download_url` is `https://github.com/WALKERKILLER/Coursive/releases/download/<tag>/<name>`, it has a positive `size` and a `digest` of the form `sha256:<64 hex>`. Per platform: `android-arm64-v8a.apk` or `android-x86_64.apk` by ABI, `windows-x64-setup.exe`, `macos-universal.dmg`, and `linux-<x64|arm64>.AppImage` only when running from an AppImage (`APPIMAGE` set). Without one the app opens the release page.
- Routes: the mirrors of 下载线路 (`GET /api/sources/market/mirrors`, [spec 0025](0025-plugin-marketplace.md)) that serve `release` files, the user's chosen mirror first, GitHub itself always included. The speed test reads the first 64 KiB of the installer through every route at once (8 s each): a route passes with `206` and `Content-Range: bytes 0-65535/<size>`, or `200` with `Content-Length: <size>`. The user can pin a route for the download; otherwise the download tries the pinned route, then the routes that passed, fastest first, then the untested and the failed.
- Download: into `<app cache>/coursive-update/`, replacing what was there. A route is abandoned when its response is not `200`, its length differs from `size`, or the finished file's SHA-256 differs from the digest; the next route then starts from the beginning. Cancel stops it; the release stays offered.
- Install: Android opens the system installer through the FileProvider (`REQUEST_INSTALL_PACKAGES`; without the user's permission the system's 安装未知应用 screen opens first). Windows starts the Inno Setup installer and quits so its files are free. macOS opens the disk image. An AppImage is copied beside the running file, made executable and renamed over it; the app then restarts it once the old process and its daemon have quit.
- Daily check: when 自动检查更新 is on (default, `update.auto`), the shell checks once the version is known and at most every 20 hours (`update.lastCheck`); a version not offered before shows a toast whose 查看 opens 设置 → 关于 (`update.notified`). Failures stay silent.
- 关于: the status line with 检查更新; for a newer release its version, a 测试版 mark, date, size, release notes and the release page; the routes with each result (`<latency> ms · <speed>`, 超时, 无法连接, 内容与 GitHub 记录不一致); 下载并安装（<size>） grows into the progress on a frosted glass pane over a slow aurora that follows the bar's head: an M3 Expressive morphing badge, the share in rolling figures, a wavy M3 Expressive bar (`app/lib/widgets/wavy_progress.dart`) that crawls toward its stop and travels while the file is checked, the downloaded and total size, the smoothed speed, the time left, the route, a note when a route is given up, and 取消; then 正在校验安装包… on a running bar; then a scalloped check mark that springs in with 安装 / 安装并重启 / 打开安装包. The states cross-fade and resize with emphasized motion (none when motion is reduced); below 440 dp the actions span the card. The channel chips and the daily-check switch follow. The links list 官网 (`https://co.ryusel.com/`), 代码仓库, 反馈问题 and 开源许可; a 支持 Coursive card at the end opens the WeChat tip code on a white card (a dialog, a bottom sheet on phones).

## Plan

1. `app/lib/features/settings/app_update.dart`: release parsing, routes, speed test, `AppUpdater` (provided in `main.dart`, checked from `shell.dart`).
2. `about_page.dart`: the 更新 group and 官网; `android_bridge.dart` and `MainActivity.kt` `installPackage`; the manifest permission.
3. Docs: features.

## Verification

- `cd app && flutter analyze && flutter test test/about_test.dart` — channel selection, asset checks, route order, a download that passes over a mirror sending altered bytes, the once-per-version daily check, and the 关于 states (release page fallback, channel switch, routes with results and pinning).
- Manual: on Linux, run an AppImage from 0.1.x, check on 测试版, watch the speed test, download and restart into the new version; on Android, install over the running app; on Windows, update through the installer.

## Evidence

- `app/test/about_test.dart` covers route fallback, channel races and replacement of a downloaded file before installation. Recheck the regular file, size and digest immediately before handoff, including a newly staged AppImage.
- `daemon/internal/bootstrap/index_health_test.go` and `daemon/internal/library/disposable_index_test.go` cover restart, interrupted index rebuilds and durable state. Keep the v5 marker. Quarantine a damaged disposable index only after validating the graph and both durable databases. Retry interrupted rebuilds on startup.
- Platform permission dialogs and restart after interactive installation still require on-device verification.

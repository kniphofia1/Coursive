import 'dart:async';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:coursive/features/settings/about_page.dart';
import 'package:coursive/features/settings/app_update.dart';
import 'package:coursive/widgets/coursive_logo.dart';
import 'package:coursive/widgets/wavy_progress.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _suffix = 'linux-x64.AppImage';

Map<String, dynamic> asset(String tag, String name, List<int> bytes, {String? digest, String host = 'github.com'}) => {
      'name': name,
      'size': bytes.length,
      'digest': digest ?? 'sha256:${sha256.convert(bytes)}',
      'browser_download_url': 'https://$host/$repoSlug/releases/download/$tag/$name',
    };

Map<String, dynamic> release(String tag, {bool pre = false, bool draft = false, List<Map>? assets}) => {
      'tag_name': tag,
      'prerelease': pre,
      'draft': draft,
      'html_url': 'https://github.com/$repoSlug/releases/tag/$tag',
      'published_at': '2026-10-20T00:00:00Z',
      'body': '## What changed\n* Faster sync',
      'assets': assets ?? const [],
    };

/// A mirror state as daemon's 下载线路 reports it.
const _mirrors = {
  'mode': 'auto',
  'mirrors': [
    {'id': 'direct', 'name': 'GitHub 直连', 'template': '', 'kinds': ['raw', 'release', 'archive']},
    {'id': 'gh-proxy', 'name': 'gh-proxy.com', 'template': 'https://gh-proxy.com/{url}', 'kinds': ['raw', 'release', 'archive']},
    {'id': 'jsdelivr', 'name': 'jsDelivr', 'template': 'https://cdn.jsdelivr.net/gh/{owner}/{repo}@{ref}/{file}', 'kinds': ['raw']},
    {'id': 'mine', 'name': 'Mine', 'template': 'https://m.example/{path}', 'kinds': ['release'], 'custom': true},
  ],
};

/// Serves [bytes] for any address holding [name], ranged when asked;
/// addresses on [tampered] hosts send altered bytes of the same size.
MockClient serve(String name, List<int> bytes, {Set<String> tampered = const {}, Set<String> down = const {}}) =>
    MockClient((req) async {
      if (down.contains(req.url.host)) throw const SocketException('down');
      if (!req.url.path.endsWith(name)) return http.Response('', 404);
      final body = tampered.contains(req.url.host) ? List.filled(bytes.length, 7) : bytes;
      final range = RegExp(r'bytes=0-(\d+)').firstMatch(req.headers['range'] ?? '');
      if (range == null) return http.Response.bytes(body, 200);
      final end = int.parse(range[1]!);
      return http.Response.bytes(body.sublist(0, end + 1), 206, headers: {'content-range': 'bytes 0-$end/${bytes.length}'});
    });

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    debugInstallerSuffix = null;
  });

  test('versions order like semantic versioning', () {
    final sorted = ['0.2.1', '0.2.0', '0.2.0-beta.10', '0.2.0-beta.2', '0.2.0-alpha.1', '0.1.9']..sort(compareVersions);
    expect(sorted, ['0.1.9', '0.2.0-alpha.1', '0.2.0-beta.2', '0.2.0-beta.10', '0.2.0', '0.2.1']);
    expect(compareVersions('0.2.0', '0.2.0'), 0);
  });

  test('the channel decides whether pre-releases count', () {
    final list = [
      release('v0.3.0-beta.1', pre: true),
      release('v0.2.1'),
      release('v0.4.0', draft: true),
      release('skill-v9.0.0'),
      release('v0.2.0'),
    ];
    expect(newerRelease(list, '0.2.0')?.version, '0.2.1', reason: 'a release is on the stable channel');
    expect(newerRelease(list, '0.2.0', channel: UpdateChannel.beta)?.version, '0.3.0-beta.1');
    expect(newerRelease(list, '0.2.0-beta.1')?.version, '0.3.0-beta.1', reason: 'a pre-release is on the beta channel');
    expect(newerRelease(list, '0.2.0-beta.1', channel: UpdateChannel.stable)?.version, '0.2.1');
    expect(newerRelease(list, '0.3.0-beta.1'), isNull);
    expect(newerRelease(list, '0.2.1'), isNull);
  });

  test('only files of the release with a digest can be installed', () {
    const tag = 'v1.0.0';
    final r = newerRelease([
      release(tag, assets: [
        asset(tag, 'coursive-1.0.0-$_suffix', [1, 2, 3]),
        asset(tag, 'coursive-1.0.0-windows-x64-setup.exe', [1], digest: ''),
        asset(tag, 'coursive-1.0.0-macos-universal.dmg', [1], host: 'evil.example'),
      ]),
    ], '0.9.0')!;
    expect([for (final a in r.assets) a.name], ['coursive-1.0.0-$_suffix']);
    expect(r.assets.single.sha256, '${sha256.convert([1, 2, 3])}');
    expect(installerSuffix(os: 'linux', abi: Abi.linuxX64, env: const {}), isNull, reason: 'a package manager owns the files');
    expect(installerSuffix(os: 'linux', abi: Abi.linuxArm64, env: const {'APPIMAGE': '/a/Coursive.AppImage'}), 'linux-arm64.AppImage');
    expect(installerSuffix(os: 'android', abi: Abi.androidX64), 'android-x86_64.apk');
    expect(installerSuffix(os: 'ios'), isNull);
  });

  test('routes are the mirrors that serve release files, the chosen one first', () {
    final url = Uri.parse('https://github.com/$repoSlug/releases/download/v1.0.0/a.apk');
    final routes = routesFor({..._mirrors, 'mode': 'mine'}, url);
    expect([for (final r in routes) r.id], ['mine', 'direct', 'gh-proxy']);
    expect('${routes[0].url}', 'https://m.example/$repoSlug/releases/download/v1.0.0/a.apk');
    expect('${routes[2].url}', 'https://gh-proxy.com/$url');
    expect([for (final r in routesFor(null, url)) r.id], ['direct'], reason: 'GitHub itself remains without daemon');
  });

  test('a download passes over a mirror that alters the file', () async {
    final dir = await Directory.systemTemp.createTemp('coursive-update-test');
    addTearDown(() => dir.delete(recursive: true));
    final bytes = List.generate(200 * 1024, (i) => i % 251);
    const tag = 'v1.0.0', name = 'coursive-1.0.0-$_suffix';
    debugInstallerSuffix = _suffix;
    final u = AppUpdater(
      version: () => '0.9.0',
      fetchReleases: () async => [release(tag, assets: [asset(tag, name, bytes)])],
      mirrors: () async => _mirrors,
      client: () => serve(name, bytes, tampered: {'gh-proxy.com'}, down: {'m.example'}),
      directory: () async => dir,
    );
    expect((await u.check())?.version, '1.0.0');
    await u.probe();
    // The ranged sample cannot show the change; GitHub's digest does.
    expect(u.probes['gh-proxy']?.ok, isTrue);
    expect(u.probes['mine']?.ok, isFalse);
    u.pin('gh-proxy');
    await u.download();
    expect(u.phase, UpdatePhase.ready);
    expect(await u.file!.readAsBytes(), bytes);
    expect(u.via?.id, 'direct');
    expect(u.probes['gh-proxy']?.error, 'mismatch');
  });

  test('a late beta lookup cannot override a newer stable check', () async {
    final stale = Completer<List>(), started = Completer<void>();
    var lookup = 0;
    final updater = AppUpdater(version: () => '0.9.0-beta.1', fetchReleases: () async {
      if (lookup++ == 0) {
        started.complete();
        return stale.future;
      }
      return [release('v1.0.0')];
    });
    final first = updater.check();
    await started.future;
    await updater.setChannel(UpdateChannel.stable);
    stale.complete([release('v2.0.0-beta.1', pre: true)]);
    await first;
    expect(updater.release?.version, '1.0.0');
  });

  test('rejects malformed tags, mislabeled betas and unsafe installer names', () {
    expect(newerRelease([release('v9.bad'), release('v2.0.0-beta.1')], '1.0.0'), isNull);
    const tag = 'v1.2.0';
    final r = newerRelease([release(tag, assets: [
      asset(tag, 'nested/bad.apk', [1]),
      asset(tag, 'bad.apk', [2], host: 'github.com:1234'),
    ])], '1.0.0');
    expect(r!.assets, isEmpty);
    expect(compareVersions('1.0.0+123', '1.0.0'), 0);
  });

  test('64 KiB probes, cancellation during verification and a swapped installer', () async {
    final dir = await Directory.systemTemp.createTemp('coursive-digest-');
    addTearDown(() => dir.delete(recursive: true));
    debugInstallerSuffix = _suffix;
    const tag = 'v1.1.0', name = 'coursive-1.1.0-$_suffix';
    final bytes = List.filled(100000, 3);
    var ranged = false;
    final updater = AppUpdater(
      version: () => '1.0.0',
      fetchReleases: () async => [release(tag, assets: [asset(tag, name, bytes)])],
      directory: () async => dir,
      client: () => MockClient((req) async {
        if (req.headers['range'] == 'bytes=0-65535') ranged = true;
        return http.Response.bytes(bytes, 200);
      }),
    );
    await updater.check();
    await updater.probe();
    expect(ranged, isTrue);
    void cancel() {
      if (updater.verifying) {
        updater.cancel();
        updater.cancel();
      }
    }
    updater.addListener(cancel);
    await updater.download();
    expect(updater.file, isNull);
    expect(updater.phase, UpdatePhase.available);
    updater.removeListener(cancel);
    await updater.download();
    expect(updater.phase, UpdatePhase.ready);
    await updater.file!.writeAsBytes(List.filled(bytes.length, 4));
    await expectLater(updater.install(), throwsFormatException);
    expect(updater.phase, UpdatePhase.failed);
    expect(updater.file, isNull);
  });

  test('the daily check tells of each version once', () async {
    final version = ValueNotifier('');
    final found = <String>[];
    var checks = 0;
    AppUpdater make() => AppUpdater(
          version: () => version.value,
          fetchReleases: () async {
            checks++;
            return [release('v1.0.0')];
          },
        );
    make().checkWhenReady(version, (r) => found.add(r.version));
    await pumpEventQueue();
    expect(checks, 0, reason: 'the version is not known yet');
    version.value = '0.9.0';
    await pumpEventQueue();
    expect(found, ['1.0.0']);
    make().checkWhenReady(version, (r) => found.add(r.version));
    await pumpEventQueue();
    expect(checks, 1, reason: 'a day has not passed');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('update.lastCheck', 0);
    make().checkWhenReady(version, (r) => found.add(r.version));
    await pumpEventQueue();
    expect(checks, 2);
    expect(found, ['1.0.0'], reason: 'the same version is not told twice');
    await prefs.setBool('update.auto', false);
    await prefs.setInt('update.lastCheck', 0);
    make().checkWhenReady(version, (r) => found.add(r.version));
    await pumpEventQueue();
    expect(checks, 2, reason: 'the automatic check is off');
  });

  Future<void> pumpAbout(WidgetTester tester, AppUpdater u, {List<String>? opened}) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ChangeNotifierProvider.value(
      value: u,
      child: MaterialApp(
        home: Scaffold(body: ListView(children: [AboutSection(open: (url) async => opened?.add(url))])),
      ),
    ));
    await tester.pump();
  }

  testWidgets('a release without an installer here opens its page', (tester) async {
    final opened = <String>[];
    final u = AppUpdater(version: () => '0.9.0', fetchReleases: () async => [release('v9.0.0')]);
    await pumpAbout(tester, u, opened: opened);
    expect(find.text('Coursive'), findsOneWidget);
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(find.textContaining('有新版本 9.0.0'), findsOneWidget);
    expect(find.text('Faster sync'), findsOneWidget, reason: 'the notes show');
    await tester.tap(find.text('前往发布页'));
    expect(opened.single, 'https://github.com/$repoSlug/releases/tag/v9.0.0');

    await tester.ensureVisible(find.text('官网'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('官网'));
    expect(opened.last, siteUrl);
    await tester.tap(find.text('反馈问题'));
    expect(Uri.parse(opened.last).path, '/$repoSlug/issues/new');
    expect(tester.takeException(), isNull);
  });

  testWidgets('switching to the beta channel checks again', (tester) async {
    final u = AppUpdater(
      version: () => '0.9.0',
      fetchReleases: () async => [release('v1.0.0-beta.1', pre: true)],
    );
    await u.load();
    await pumpAbout(tester, u);
    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();
    expect(find.text('已是最新版本'), findsOneWidget);
    await tester.tap(find.widgetWithText(ChoiceChip, '测试版'));
    await tester.pumpAndSettle();
    expect(u.channel, UpdateChannel.beta);
    expect(find.textContaining('有新版本 1.0.0-beta.1'), findsOneWidget);
    expect((await SharedPreferences.getInstance()).getString('update.channel'), 'beta');
  });

  testWidgets('an installer here shows its routes, tested, and the download', (tester) async {
    debugInstallerSuffix = _suffix;
    final bytes = List.generate(100 * 1024, (i) => i % 13);
    const tag = 'v1.0.0', name = 'coursive-1.0.0-$_suffix';
    final u = AppUpdater(
      version: () => '0.9.0',
      fetchReleases: () async => [release(tag, assets: [asset(tag, name, bytes)])],
      mirrors: () async => _mirrors,
      client: () => serve(name, bytes, down: {'m.example'}),
    );
    // The speed test reads through real streams.
    await tester.runAsync(() async {
      await u.check();
      await u.probe();
    });
    await pumpAbout(tester, u);
    await tester.pumpAndSettle();
    expect(find.text('下载并安装（100 KB）'), findsOneWidget);
    expect(find.textContaining('经 '), findsOneWidget, reason: 'the fastest route is named');
    await tester.tap(find.text('下载线路'));
    await tester.pumpAndSettle();
    expect(find.text('gh-proxy.com'), findsOneWidget);
    expect(find.text('无法连接'), findsOneWidget, reason: 'the custom mirror is down');
    await tester.ensureVisible(find.text('Mine'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mine'));
    await tester.pumpAndSettle();
    expect(u.pinned, 'mine');
    expect(tester.takeException(), isNull);
  });

  testWidgets('the download shows its share, speed, time left and route, then the install', (tester) async {
    debugInstallerSuffix = _suffix;
    const tag = 'v1.0.0', name = 'coursive-1.0.0-$_suffix';
    final bytes = List.filled(4 * 1024 * 1024, 1);
    final u = AppUpdater(
      version: () => '0.9.0',
      fetchReleases: () async => [release(tag, assets: [asset(tag, name, bytes)])],
      client: () => serve(name, bytes),
    );
    await tester.runAsync(() async {
      await u.check();
      await u.probe();
    });
    u
      ..phase = UpdatePhase.downloading
      ..received = bytes.length ~/ 2
      ..speed = 512 * 1024
      ..via = UpdateRoute('ghfast', 'ghfast.top', Uri());
    Widget app({bool still = false}) => ChangeNotifierProvider.value(
          value: u,
          child: MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(disableAnimations: still),
              child: Scaffold(body: ListView(children: [AboutSection(open: (_) async {})])),
            ),
          ),
        );
    addTearDown(tester.view.reset);
    for (final width in [360.0, 1000.0]) {
      tester.view.physicalSize = Size(width, 1400);
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(app());
      // The snake, the cookie and the aurora keep moving; time passes instead of settling.
      await tester.pump(const Duration(seconds: 2));
      expect(find.bySemanticsLabel('50%'), findsOneWidget, reason: 'the rolling share reads as one figure');
      expect(find.byType(WavyProgress), findsOneWidget);
      expect(find.text('2.0 MB / 4.0 MB'), findsOneWidget);
      expect(find.text('512 KB/s'), findsOneWidget);
      expect(find.text('剩余 4 秒'), findsOneWidget);
      expect(find.text('经 ghfast.top'), findsOneWidget);
      expect(find.byTooltip('取消'), findsOneWidget);
      expect(tester.takeException(), isNull, reason: 'no overflow at $width');
    }
    // Reduced motion stills everything, so the page settles.
    await tester.pumpWidget(app(still: true));
    await tester.pumpAndSettle();
    u
      ..phase = UpdatePhase.ready
      ..pin(null);
    await tester.pumpAndSettle();
    expect(find.text('安装包已下载并通过校验'), findsOneWidget);
    final action = switch (Platform.operatingSystem) {
      'macos' => '打开安装包',
      'android' => '安装',
      _ => '安装并重启',
    };
    expect(find.text(action), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the logo heads the page and the tip code shows only on request', (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final u = AppUpdater(version: () => '0.9.0', fetchReleases: () async => []);
    await tester.pumpWidget(ChangeNotifierProvider.value(
      value: u,
      child: MaterialApp(home: Scaffold(body: ListView(children: [AboutSection(open: (_) async {})]))),
    ));
    expect(find.byType(CoursiveLogo), findsOneWidget);
    expect(find.text('开源许可'), findsOneWidget);
    expect(find.bySemanticsLabel('微信赞赏码'), findsNothing, reason: 'the code is not on the page');
    await tester.ensureVisible(find.text('支持 Coursive'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('赞赏'));
    await tester.pumpAndSettle();
    expect(find.text('请作者喝杯咖啡'), findsOneWidget);
    expect(find.bySemanticsLabel('微信赞赏码'), findsOneWidget);
    expect(find.text('微信扫一扫'), findsOneWidget);
    expect(find.textContaining('截屏'), findsOneWidget, reason: 'a phone gets the screenshot hint');
    expect(tester.takeException(), isNull);
  });
}

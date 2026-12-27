import 'package:coursive/app.dart';
import 'package:coursive/core/api.dart';
import 'package:coursive/features/home/canvas_preview.dart';
import 'package:coursive/features/home/canvas_start.dart';
import 'package:coursive/features/settings/library_sync_page.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/shell_fixture.dart' as shell;

void main() {
  test(
    'action feedback keeps safe reasons and strips paths, bodies and secrets',
    () {
      expect(errorText(ApiError(507, '网盘空间不足')), '网盘空间不足');
      expect(errorText(ApiError(429, 'HTTP 429')), l10n.actionRate);
      for (final raw in [
        '上游错误 /Users/me/private',
        '响应 {"token":"secret"}',
        '授权失败 Bearer hidden',
        '密钥失效 sk-example',
        '私密信息 foo@example.org',
      ]) {
        expect(errorText(ApiError(500, raw)), l10n.commonTryAgain);
      }
    },
  );

  testWidgets(
    'connection banner offers retry and leaves the rest of the window interactive',
    (t) async {
      var retry = 0, taps = 0;
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                Center(
                  child: TextButton(
                    onPressed: () => taps++,
                    child: const Text('surface'),
                  ),
                ),
                Align(
                  alignment: Alignment.topCenter,
                  child: ConnectionBanner(failed: false, retry: () => retry++),
                ),
              ],
            ),
          ),
        ),
      );
      await t.tap(find.text('surface'));
      await t.tap(find.text(l10n.commonRetry));
      expect((taps, retry), (1, 1));
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('narrow dark pairing instructions can scroll and close', (
    t,
  ) async {
    t.view.physicalSize = const Size(350, 530);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => const PairingDialog(
                  codes: ['{"url":"https://192.0.2.1:8787","code":"fixture"}'],
                  usb: false,
                ),
              ),
              child: const Text('pair'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('pair'));
    await t.pumpAndSettle();
    expect(find.text(l10n.syncScanHint), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.tap(find.text(l10n.commonClose));
    await t.pumpAndSettle();
    expect(find.byType(PairingDialog), findsNothing);
  });

  testWidgets('empty rename stays in the dialog and makes no write', (t) async {
    final (api, _) = await shell.pump(
      t,
      const CanvasGrid(),
      canvases: [
        {
          'id': 'one',
          'kind': 'notebook',
          'title': 'lecture',
          'pack_ids': [],
          'pinned': false,
          'card_count': 1,
          'pending_drafts': 0,
          'updated_at': 1,
          'last_opened_at': 0,
        },
      ],
    );
    await t.pumpAndSettle();
    t
        .widget<CanvasCanvasPreviewCard>(
          find.byType(CanvasCanvasPreviewCard).first,
        )
        .onRename();
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextFormField), '  ');
    await t.tap(find.text(l10n.commonSave));
    await t.pumpAndSettle();
    expect(find.text(l10n.canvasNameRequired), findsOneWidget);
    expect(api.patched, isEmpty);
    expect(t.takeException(), isNull);
  });
}

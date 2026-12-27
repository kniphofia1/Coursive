import 'dart:io';

import 'package:coursive/core/app_state.dart';
import 'package:coursive/features/settings/data_settings.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'support/assistant_models.dart';

class _ImportApi extends FakeApi {
  _ImportApi(this.fail);
  final bool fail;
  int uploads = 0;
  final discarded = <String>[];

  @override
  Future<dynamic> delete(String path) async {
    discarded.add(path);
    return {};
  }

  final chunks = <int>[];

  @override
  Future<dynamic> upload(
    String path,
    Map<String, String> query,
    Stream<List<int>> data,
    int length,
  ) async {
    uploads++;
    expect(path, '/api/data/import');
    expect(length, 150000);
    await for (final chunk in data) {
      chunks.add(chunk.length);
      expect(chunk.first, 7);
    }
    if (fail) throw StateError('fixture import failed');
    return {'id': 'preview'};
  }
}

void main() {
  for (final mode in ['cancel', 'success', 'failure']) {
    testWidgets(
      'Android backup picker handles $mode and removes its staged ZIP',
      (t) async {
        final dir = Directory.systemTemp.createTempSync(
          'coursive-restore-test-',
        );
        addTearDown(() => dir.deleteSync(recursive: true));
        final staged = File('${dir.path}/staged.zip');
        if (mode != 'cancel') staged.writeAsBytesSync(List.filled(150000, 7));
        const channel = MethodChannel('coursive/android');
        var picks = 0;
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'pickBackup');
          picks++;
          return mode == 'cancel' ? null : staged.path;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

        final api = _ImportApi(mode == 'failure');
        final app = FakeApp(api);
        addTearDown(app.dispose);
        await t.pumpWidget(
          ChangeNotifierProvider<AppState>.value(
            value: app,
            child: MaterialApp(
              home: Scaffold(
                body: SingleChildScrollView(
                  child: DataSettings(
                    api: (method, path, [body]) async =>
                        path == '/api/data/estimate' ? {'media_files': 0} : {},
                    events: const Stream.empty(),
                  ),
                ),
              ),
            ),
          ),
        );
        await t.pump();
        await t.pump(const Duration(milliseconds: 400));
        final button = t.widget<OutlinedButton>(
          find.widgetWithText(OutlinedButton, l10n.backupRestoreFrom),
        );
        // Start the button's async callback in the real IO zone for File.openRead.
        late Future<void> restoring;
        await t.runAsync(() async {
          restoring = (button.onPressed! as Future<void> Function())();
          if (mode == 'success') {
            // The ZIP can disappear before its delete Future resumes. Wait
            // for the preview route so the next pump builds the dialog.
            final navigator = t.state<NavigatorState>(find.byType(Navigator));
            final limit = DateTime.now().add(const Duration(seconds: 5));
            while (!navigator.canPop() && DateTime.now().isBefore(limit)) {
              await Future<void>.delayed(const Duration(milliseconds: 10));
            }
          } else {
            await restoring.timeout(const Duration(seconds: 5));
          }
        });
        await t.pump();
        await t.pump(const Duration(milliseconds: 400));
        expect(picks, 1);
        expect(staged.existsSync(), isFalse);
        expect(api.uploads, mode == 'cancel' ? 0 : 1);
        if (mode != 'cancel') {
          expect(api.chunks.length, greaterThan(1));
          expect(api.chunks.reduce((a, b) => a + b), 150000);
        }
        if (mode == 'success') {
          expect(find.byType(AlertDialog), findsOneWidget);
          await t.tap(find.text(l10n.commonCancel));
          await t.pump();
          await t.pump(const Duration(milliseconds: 400));
          await t.runAsync(() => restoring.timeout(const Duration(seconds: 5)));
          expect(api.discarded, ['/api/data/import/preview']);
        } else {
          expect(find.byType(AlertDialog), findsNothing);
          if (mode == 'failure') {
            expect(find.textContaining('fixture import failed'), findsNothing);
            expect(
              find.textContaining(
                l10n.backupRestoreFailed(l10n.commonTryAgain),
              ),
              findsOneWidget,
            );
          }
        }
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }
}

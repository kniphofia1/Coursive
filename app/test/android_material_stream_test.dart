import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:coursive/core/android_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('coursive/android');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'selecting unknown-length material reads no bytes until the upload asks',
    () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'pickCanvasMaterials':
            return [
              {'id': 'selected', 'name': '课堂录像.mp4', 'length': null},
            ];
          case 'nextMaterialChunk':
            return Uint8List.fromList([1, 2, 3]);
          case 'releaseCanvasMaterials':
            expect(call.arguments['ids'], ['selected']);
            return null;
          default:
            fail(call.method);
        }
      });
      final file = (await AndroidBridge.pickCanvasMaterials([
        'mp4',
      ], multiple: false)).single;
      expect(file.length, isNull);
      expect(calls, ['pickCanvasMaterials']);
      expect(await file.openRead().first, [1, 2, 3]);
      await Future<void>.delayed(Duration.zero);
      expect(calls, [
        'pickCanvasMaterials',
        'nextMaterialChunk',
        'releaseCanvasMaterials',
      ]);
    },
  );

  test('provider error releases the selected stream', () async {
    var closed = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'nextMaterialChunk') {
        throw PlatformException(code: 'read');
      }
      if (call.method == 'releaseCanvasMaterials') closed = true;
      return null;
    });
    const file = AndroidMaterial('selected', '讲义.md', 13);
    await expectLater(
      file.openRead().drain<void>(),
      throwsA(isA<PlatformException>()),
    );
    expect(closed, isTrue);
  });
}

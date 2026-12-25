import 'package:coursive/core/app_state.dart';
import 'package:coursive/core/daemon_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/assistant_models.dart';

class _EmbeddedApp extends AppState {
  _EmbeddedApp(this.client) : super(DaemonService());
  FakeApi? client;
  int reads = 0;

  @override
  bool get connected => client != null;

  @override
  FakeApi get api {
    reads++;
    return client!;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('only the current embedded client can publish its health', () async {
    final old = FakeApi(), current = FakeApi();
    final app = _EmbeddedApp(old);
    addTearDown(old.close);
    addTearDown(current.close);
    addTearDown(app.dispose);
    var updates = 0;
    app.addListener(() => updates++);

    final pending = app.refreshHealth();
    app.client = current;
    final fresh = app.refreshHealth();
    current.read!.complete({'ffmpeg': true});
    await fresh;
    expect(app.health['ffmpeg'], isTrue);

    old.read!.complete({'ffmpeg': false});
    await pending;
    expect(app.health['ffmpeg'], isTrue);
    expect(updates, 1);
  });

  test(
    'disconnect during a probe leaves the last health snapshot intact',
    () async {
      final client = FakeApi();
      final app = _EmbeddedApp(client)..health = {'ffmpeg': true};
      addTearDown(client.close);
      addTearDown(app.dispose);

      final pending = app.refreshHealth();
      app.client = null;
      final reads = app.reads;
      client.read!.complete({'ffmpeg': false});
      await pending;
      expect(app.health['ffmpeg'], isTrue);
      expect(app.reads, reads);
    },
  );
}

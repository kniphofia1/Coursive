import 'dart:async';

import 'package:coursive/widgets/toast.dart';
import 'package:coursive/core/api.dart';
import 'package:coursive/core/app_state.dart';
import 'package:coursive/core/daemon_service.dart';
import 'package:coursive/features/home/external_action_inbox.dart';
import 'package:coursive/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:coursive/features/study_canvas/study_canvas.dart';
import 'package:coursive/features/study_canvas/study_document.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/desk_capture.dart';
import 'support/toasts.dart';

class _Actions extends Api {
  _Actions() : super('http://127.0.0.1:9', 'fixture');
  final pending = <Map>[];
  final decisions = <String>[];
  final bodies = <Object?>[];
  bool failOnce = false;
  @override
  Future<dynamic> get(String path, [Map<String, String>? query]) async =>
      List.of(pending);
  @override
  Future<dynamic> post(String path, [Object? body, Duration? timeout]) async {
    decisions.add(path);
    bodies.add(body);
    if (failOnce) {
      failOnce = false;
      throw StateError("下载队列不可用");
    }
    if (path.endsWith('/undo')) return {'undone': true};
    if (pending.first['action'] == 'propose_schedule' &&
        path.endsWith('/accept')) {
      pending.clear();
      return {
        'receipt': {'undo_id': 'schedule-receipt'},
      };
    }
    if (pending.first['action'] == 'create_canvas' &&
        path.endsWith('/accept')) {
      pending.first['approved'] = true;
    } else {
      pending.clear();
    }
    return {'state': 'accepted', 'open': false};
  }
}

class _App extends AppState {
  _App() : super(DaemonService());
  @override
  final _Actions api = _Actions();
  @override
  bool get connected => true;
  final stream = StreamController<Map<String, dynamic>>.broadcast();
  @override
  Stream<Map<String, dynamic>> get events => stream.stream;
}

Future<_App> _showReceipts(WidgetTester t, {int count = 5}) async {
  final app = _App();
  await t.pumpWidget(
    const MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: Locale('zh'),
      home: Scaffold(),
    ),
  );
  final inbox = ExternalActionInbox(app, t.element(find.byType(Scaffold)));
  addTearDown(() async {
    inbox.dispose();
    await app.stream.close();
  });

  // The daemon can deliver several receipts before Flutter builds one frame.
  for (var i = 1; i <= count; i++) {
    app.stream.add({
      'type': 'desk_receipt',
      'data': {'receipt_id': 'receipt-$i'},
    });
  }
  await t.pumpAndSettle();
  return app;
}

void main() {
  testWidgets('navigation undo returns to the same screen only for its own route', (t) async {
    final app = _App();
    late BuildContext shell;
    await t.pumpWidget(MaterialApp(
      home: Builder(builder: (context) {
        shell = context;
        return const Scaffold(body: Text('Library'));
      }),
    ));
    final inbox = ExternalActionInbox(app, shell);
    final nav = Navigator.of(shell);
    void push(String id) {
      nav.push(MaterialPageRoute<void>(
        settings: RouteSettings(name: '/desk-action/$id'),
        builder: (_) => Scaffold(body: Text(id)),
      ));
    }
    void undo(String id) => app.stream.add({
      'type': 'desk_restore_canvas',
      'data': {'request_id': id},
    });

    push('first');
    await t.pumpAndSettle();
    push('second');
    await t.pumpAndSettle();
    undo('first');
    await t.pumpAndSettle();
    expect(find.text('second'), findsOneWidget);
    undo('second');
    await t.pumpAndSettle();
    expect(find.text('first'), findsOneWidget);
    undo('first');
    await t.pumpAndSettle();
    expect(find.text('Library'), findsOneWidget);
    inbox.dispose();
    await app.stream.close();
  });

  testWidgets('completed task leaves the foreground interactive and offers shared undo', (t) async {
    final app = _App();
    late BuildContext shell;
    var taps=0;
    await t.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('zh'),
      home: Builder(builder: (ctx) {
        shell=ctx;
        return Scaffold(body: Center(child: TextButton(onPressed: () => taps++,child: const Text('继续学习'))));
      }),
    ));
    final inbox=ExternalActionInbox(app,shell);
    app.stream.add({'type':'desk_receipt','data':{'receipt_id':'receipt-test'}});
    await t.pumpAndSettle();
    expect(find.text('外部助手已完成操作'),findsOneWidget);
    expect(find.byKey(const ValueKey('external-action-card')),findsNothing);
    await t.tap(find.text('继续学习'));
    expect(taps,1);
    await t.tap(find.text('撤销'));
    await t.pumpAndSettle();
    expect(app.api.decisions,['/api/desk-actions/receipt-test/undo']);
    inbox.dispose();
    await app.stream.close();
  });

  final undoCard = find.byKey(const ValueKey('external-action-undo-card'));

  testWidgets('one close dismisses a burst of task receipts without undo', (
    t,
  ) async {
    final app = await _showReceipts(t);
    expect(undoCard, findsOneWidget);
    await t.tap(find.text('关闭'));
    await t.pumpAndSettle();
    expect(undoCard, findsNothing);
    expect(app.api.decisions, isEmpty);
  });

  testWidgets('expiry leaves no older receipt under the latest one', (t) async {
    final app = await _showReceipts(t);
    await t.pump(const Duration(seconds: 7));
    await t.pumpAndSettle();
    expect(undoCard, findsNothing);
    expect(app.api.decisions, isEmpty);
  });

  testWidgets('only the latest receipt can be undone after a burst', (t) async {
    final app = await _showReceipts(t);
    await t.tap(find.text('撤销'));
    await t.pumpAndSettle();
    expect(app.api.decisions, ['/api/desk-actions/receipt-5/undo']);
    expect(undoCard, findsNothing);
  });

  testWidgets('a late tap cannot undo or dismiss a replacement receipt', (
    t,
  ) async {
    final app = await _showReceipts(t, count: 1);
    final tap = await t.startGesture(t.getCenter(find.text('撤销')));
    app.stream.add({
      'type': 'desk_receipt',
      'data': {'receipt_id': 'replacement'},
    });
    await t.idle();
    await tap.up();
    await t.pumpAndSettle();
    expect(app.api.decisions, isEmpty);
    expect(undoCard, findsOneWidget);
    await t.tap(find.text('撤销'));
    await t.pumpAndSettle();
    expect(app.api.decisions, ['/api/desk-actions/replacement/undo']);
    expect(undoCard, findsNothing);
  });

  testWidgets(
    'one request follows a pushed canvas and accepts or dismisses there',
    (t) async {
      SharedPreferences.setMockInitialValues({});
      t.view.physicalSize = const Size(1280, 850);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final app = _App();
      final boundary = GlobalKey();
      late BuildContext shell;
      var backTaps = 0;
      await loadDeskCaptureFonts(t);
      await t.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('zh'),
            home: Builder(
              builder: (ctx) {
                shell = ctx;
                return const Scaffold(body: Text('Home'));
              },
            ),
          ),
        ),
      );
      final inbox = ExternalActionInbox(app, shell);
      final api = fixture.FixtureApi(StudyDocument().json());
      api.responses['${api.canvasPath('fixture')}/document'] = api.doc;
      for (final action in ['dismiss', 'accept']) {
        app.api.pending.add({
          'remember_canvas': action == 'accept',
          'request_id': action,
          'action': 'open_canvas',
          'input': {'title': '课程笔记'},
          'caller': 'MCP',
        });
        app.stream.add({'type': 'desk_action'});
        await t.pumpAndSettle();
        if (action == 'dismiss') {
          unawaited(
            Navigator.of(shell).push<void>(
              MaterialPageRoute(
                builder: (_) => Scaffold(
                  body: StudyCanvas.notebook(
                    api: api,
                    id: 'fixture',
                    name: '课程笔记',
                    onBack: () => backTaps++,
                  ),
                ),
              ),
            ),
          );
          await t.pumpAndSettle();
        }
        expect(
          find.textContaining('这台设备会记住该画布'),
          action == 'accept' ? findsOneWidget : findsNothing,
        );
        expect(find.byType(StudyCanvas), findsOneWidget);
        expect(find.byType(MaterialBanner), findsNothing);
        final card = find.byKey(const ValueKey('external-action-card'));
        expect(card, findsOneWidget);
        if (action == 'dismiss') {
          expect(t.getSize(card).width, lessThanOrEqualTo(460));
          expect(t.getTopLeft(find.byType(StudyCanvas)).dy, 0);
          for (final width in [740.0, 1280.0]) {
            t.view.physicalSize = Size(width, 850);
            await t.pumpAndSettle();
            final tools = find.byKey(const ValueKey('study-top-tools'));
            expect(t.getRect(card).top, greaterThan(t.getRect(tools).bottom));
            await t.tap(find.byTooltip('返回'));
            await t.pumpAndSettle();
          }
          expect(backTaps, 2);
          unawaited(showDialog<void>(context: t.element(find.byType(StudyCanvas)),
            builder: (dialog) => AlertDialog(actions: [
              TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Close')),
            ])));
          await t.pumpAndSettle();
          expect(find.text('确认执行').hitTestable(), findsNothing);
          await t.tap(find.text('Close'));
          await t.pumpAndSettle();
          expect(find.text('确认执行').hitTestable(), findsOneWidget);
          await t.tap(find.text('稍后处理'));
          await t.pumpAndSettle();
          expect(find.byKey(const ValueKey('external-action-pill')), findsOneWidget);
          expect(find.text('确认执行'), findsNothing);
          expect(app.api.decisions, isEmpty);
          await t.tap(find.text('查看'));
          await t.pumpAndSettle();
          expect(card, findsOneWidget);
          await captureDeskWidget(
            t,
            boundary,
            'COURSIVE_CANVAS_BANNER_CAPTURE',
          );
        }
        await t.tap(find.text(action == 'accept' ? '确认执行' : '忽略'));
        await t.pumpAndSettle();
        expect(app.api.decisions.last, '/api/desk-actions/$action/$action');
        expect(card, findsNothing);
        expect(find.byType(MaterialBanner), findsNothing);
      }
      expect(app.api.decisions, hasLength(2));
      inbox.dispose();
      await app.stream.close();
    },
  );
  testWidgets('requests arriving under a modal wait for its dismissal', (t) async {
    final app = _App();
    late BuildContext host;
    await t.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('zh'),
      home: Builder(builder: (context) {
        host = context;
        return const Scaffold(body: SizedBox.expand());
      }),
    ));
    final inbox = ExternalActionInbox(app, host);
    unawaited(showDialog<void>(context: host, barrierDismissible: false,
      builder: (dialog) => AlertDialog(actions: [
        TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Close')),
      ])));
    await t.pumpAndSettle();
    app.api.pending.add({'request_id': 'modal', 'caller': 'MCP',
      'action': 'open_canvas', 'input': {'title': 'Canvas'}});
    await inbox.refresh();
    await t.pumpAndSettle();
    expect(find.text('确认执行').hitTestable(), findsNothing);
    await t.tapAt(const Offset(60, 60));
    expect(app.api.decisions, isEmpty);
    await t.tap(find.text('Close'));
    await t.pumpAndSettle();
    await t.tap(find.text('确认执行'));
    await t.pumpAndSettle();
    expect(app.api.decisions, ['/api/desk-actions/modal/accept']);
    inbox.dispose();
    await app.stream.close();
  });

  testWidgets('creation requires foreground approval before navigating once', (
    t,
  ) async {
    final app = _App();
    final boundary = GlobalKey();
    late BuildContext host;
    await loadDeskCaptureFonts(t);
    await t.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('zh'),
          home: Builder(
            builder: (context) {
              host = context;
              return const Scaffold(body: SizedBox.expand());
            },
          ),
        ),
      ),
    );
    final opened = <Map>[];
    final inbox = ExternalActionInbox(
      app,
      host,
      navigate: (_, item) async {
        opened.add(item);
      },
    );
    final request = {
      'request_id': 'request-1',
      'caller': 'MCP · fixture',
      'action': 'create_canvas',
      'canvas_id': 'nb:test',
      'input': {'title': '线性代数复习'},
    };
    app.api.pending.add(request);
    app.stream.add({'type': 'desk_action'});
    await t.pump();
    await t.pumpAndSettle();
    expect(opened, isEmpty);
    expect(find.textContaining('线性代数复习'), findsOneWidget);
    expect(t.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);
    expect(find.byType(CheckboxListTile), findsNothing);
    await t.tap(find.text('本次会话信任当前画布'));
    await t.pumpAndSettle();
    await captureDeskWidget(t, boundary, 'COURSIVE_GRANT_CAPTURE');
    await t.tap(find.text('确认执行'));
    await t.pumpAndSettle();
    expect(opened.single['id'], 'nb:test');
    await inbox.refresh();
    expect(opened, hasLength(1));
    expect(find.byType(MaterialBanner), findsNothing);
    expect(toastText, findsNothing);
    expect(app.api.decisions, ['/api/desk-actions/request-1/accept']);
    expect(app.api.bodies.single, {'trust_canvas': true});
    inbox.dispose();
    await app.stream.close();
  });
  testWidgets(
    'a cloud upload requires review of the specific file and resolved endpoint',
    (t) async {
      final app = _App();
      final boundary = GlobalKey();
      late BuildContext host;
      await loadDeskCaptureFonts(t);
      await t.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('zh'),
            home: Builder(
              builder: (ctx) {
                host = ctx;
                return const Scaffold(body: SizedBox.expand());
              },
            ),
          ),
        ),
      );
      final inbox = ExternalActionInbox(app, host);
      const destination = 'https://storage.example.test/course/handout.pdf';
      const fingerprint =
          'b13f4f371063b92b3129d52806e819e98491ab2e14cd47938a32de13577cf411';
      final request = {
        'request_id': 'one-file',
        'action': 'request_material_prepare',
        'caller': 'MCP',
        'phase': 'upload',
        'input': {'path': '复习/讲义.pdf', 'action': 'mineru'},
        'preparation': {
          'size': 4096,
          'sha256': fingerprint,
          'provider': 'MinerU',
          'destination': 'https://mineru.net/api/v4/file-urls/batch',
        },
        'upload_destination': destination,
      };
      for (final approve in [false, true]) {
        final challenge = approve ? 'second' : 'first';
        app.api.pending.add({...request, 'challenge': challenge});
        app.stream.add({'type': 'desk_action'});
        await t.pump();
        await t.pumpAndSettle();
        expect(find.byType(Checkbox), findsNothing);
        expect(find.byType(CheckboxListTile), findsNothing);
        await t.tap(find.text('查看单文件授权'));
        await t.pumpAndSettle();
        final dialog = find.byType(AlertDialog);
        for (final expected in [
          '复习/讲义.pdf',
          '4096 B',
          fingerprint,
          'MinerU',
          destination,
          '请核对接收地址',
        ]) {
          expect(
            find.descendant(
              of: dialog,
              matching: find.textContaining(expected),
            ),
            findsOneWidget,
          );
        }
        expect(app.api.decisions.length, approve ? 1 : 0);
        if (!approve) {
          await captureDeskWidget(t, boundary, 'COURSIVE_CLOUD_CAPTURE');
        }
        final button = find.descendant(
          of: dialog,
          matching: find.widgetWithText(
            approve ? FilledButton : TextButton,
            approve ? '允许上传此文件' : '取消',
          ),
        );
        await t.tap(button);
        await t.pumpAndSettle();
        expect(
          app.api.decisions.last,
          endsWith(approve ? '/one-file/consent' : '/one-file/dismiss'),
        );
        expect(app.api.bodies.last, approve ? {'challenge': challenge} : null);
      }
      inbox.dispose();
      await app.stream.close();
    },
  );
  testWidgets('a confirmed schedule offers receipt undo above the page', (
    t,
  ) async {
    final app = _App();
    late BuildContext host;
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('zh'),
        home: Builder(
          builder: (ctx) {
            host = ctx;
            return const Scaffold(body: SizedBox.expand());
          },
        ),
      ),
    );
    final inbox = ExternalActionInbox(app, host);
    app.api.pending.add({
      'request_id': 'schedule',
      'caller': 'MCP',
      'action': 'propose_schedule',
      'input': {'title': 'Review'},
    });
    await inbox.refresh();
    await t.pumpAndSettle();
    await t.tap(find.text('确认执行'));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('external-action-undo-card')), findsOneWidget);
    expect(find.text('已添加日程'), findsOneWidget);
    expect(toastText, findsNothing);
    expect(find.byType(MaterialBanner), findsNothing);
    await t.tap(find.text('撤销'));
    await t.pumpAndSettle();
    expect(app.api.decisions.last, '/api/desk-actions/schedule-receipt/undo');
    expect(find.byKey(const ValueKey('external-action-undo-card')), findsNothing);
    expect(find.byType(MaterialBanner), findsNothing);
    inbox.dispose();
    await app.stream.close();
  });
  testWidgets(
    'download confirmation errors replace stale feedback and allow retry',
    (t) async {
      final app = _App();
      late BuildContext host;
      await t.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('zh'),
          home: Builder(
            builder: (ctx) {
              host = ctx;
              return const Scaffold(body: SizedBox.expand());
            },
          ),
        ),
      );
      final inbox = ExternalActionInbox(app, host);
      app.api.pending.add({
        'request_id': 'download',
        'caller': 'MCP',
        'action': 'request_lecture_download',
        'input': {
          'lecture_ids': ['lesson'],
        },
      });
      app.api.failOnce = true;
      await inbox.refresh();
      await t.pumpAndSettle();
      Toast.show(host, '旧反馈');
      await t.pumpAndSettle();
      await t.tap(find.text('确认执行'));
      await t.pumpAndSettle();
      expect(find.text('旧反馈'), findsNothing);
      expect(find.textContaining('下载队列不可用'), findsOneWidget);
      expect(toastAction, findsNothing);
      await t.tap(find.text('确认执行'));
      await t.pumpAndSettle();
      expect(find.byType(MaterialBanner), findsNothing);
      await t.pump(const Duration(seconds: 7));
      await t.pumpAndSettle();
      expect(toastText, findsNothing);
      inbox.dispose();
      await app.stream.close();
    },
  );
}

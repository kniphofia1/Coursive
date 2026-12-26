import 'dart:async';
import 'dart:ui' as ui;

import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_pdf.dart' as pdf;
import 'support/study_ink.dart' show sheet;

const preview = ValueKey('anchor-preview');
const back = ValueKey('study-previous-view');
Map<String, dynamic> link(String id, String from, String word, String to, {Map<String, dynamic>? target}) => {
  'id': id,
  'relation': 'define',
  'preview': 'Read about $word',
  'source': {'kind': 'text', 'card': from, 'start': 0, 'end': word.length, 'quote': word},
  'target': target ?? {'kind': 'card', 'card': to},
};

StudyCard note(
  String id,
  String text,
  double x, {
  List<Map> links = const [],
  bool term = false,
  String format = 'markdown',
}) => StudyCard(
  id: id,
  type: 'text',
  layer: 'main',
  title: 'Title $id',
  text: text,
  format: format,
  rect: Rect.fromLTWH(x, 210, 300, 260),
  anchorLinks: links,
  termScope: term ? 'botany' : '',
  termSlug: term ? 'seed' : '',
);

fixture.FixtureApi chain({String format = 'markdown'}) => fixture.FixtureApi(
  (sheet()
        ..cards.addAll([
          note(
            'main',
            'Read Seed here',
            20,
            links: [link('seed-link', 'main', 'Seed', 'side')],
            format: format,
          ),
          note(
            'side',
            'See Growth here',
            1820,
            links: [link('grow-link', 'side', 'Growth', 'more')],
            term: true,
          ),
          note('more', 'A new plant', 3820),
        ]))
      .json(),
);

Offset hit(WidgetTester t, String line, String word) {
  final p = t.renderObject<RenderParagraph>(
    find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == line).first,
  );
  final i = line.indexOf(word);
  return p.localToGlobal(
    p.getBoxesForSelection(TextSelection(baseOffset: i, extentOffset: i + word.length)).first.toRect().center,
  );
}

Future<void> tapAt(WidgetTester t, Offset p) async {
  await t.tapAt(p);
  await t.pumpAndSettle();
}

class _MemoryApi extends fixture.FixtureApi {
  _MemoryApi() : super(chain(format: 'text').doc);
  int reads = 0;
  final pending = Completer<dynamic>();
  @override
  Future<dynamic> canvasMemory(String id) async {
    expect(id, 'lec:fixture');
    reads++;
    return pending.future;
  }
}

void main() {
  testWidgets('mastery is opt-in and reversible and never updates the document', (t) async {
    final api = _MemoryApi();
    final doc = (await fixture.open(t, api)).currentState!.document!;
    final revision = doc.edit;
    final text = find.byWidgetPredicate(
      (w) => w is SelectableText && w.textSpan?.toPlainText() == 'Read Seed here',
    );
    double opacity() => t
        .widget<SelectableText>(text)
        .textSpan!
        .children!
        .firstWhere((s) => s.toPlainText() == 'Seed')
        .style!
        .decorationColor!
        .a;
    final field = t.renderObject<RenderEditable>(
      find.byElementPredicate((e) => e is RenderObjectElement && e.renderObject is RenderEditable).first,
    );
    final box = field
        .getBoxesForSelection(const TextSelection(baseOffset: 5, extentOffset: 9))
        .first
        .toRect();
    await tapAt(t, field.localToGlobal(box.center));
    await t.tap(find.byKey(const ValueKey('anchor-read-term')));
    await t.pumpAndSettle();
    final toggle = find.byKey(const ValueKey('anchor-dim'));
    expect(api.reads, 0);
    expect(opacity(), 1);
    await t.tap(toggle);
    await t.pumpAndSettle();
    expect(api.reads, 1);
    api.pending.complete({
      'cards': {
        'side': {'mastery': 'mastered'},
      },
    });
    await t.pumpAndSettle();
    expect(opacity(), lessThan(.5));
    await t.tap(toggle);
    await t.pumpAndSettle();
    expect(opacity(), 1);
    expect(doc.edit, revision);
    await fixture.close(t);
  });

  testWidgets('a recording follows the time in milliseconds, then returns paused', (t) async {
    final player = fixture.FixturePlayer();
    final api = fixture.FixtureApi(
      (sheet()
            ..cards.addAll([
              note(
                'main',
                'See video',
                20,
                links: [
                  link(
                    'jump',
                    'main',
                    'video',
                    'lecture',
                    target: {'kind': 'media', 'card': 'lecture', 'from_ms': 7200, 'to_ms': 9000},
                  ),
                ],
              ),
              StudyCard(
                id: 'lecture',
                type: 'lecture',
                layer: 'main',
                rect: const Rect.fromLTWH(2100, 220, 640, 360),
              ),
            ]))
          .json(),
    );
    await fixture.open(t, api, player: player);
    await tapAt(t, hit(t, 'See video', 'video'));
    await t.tap(find.byKey(const ValueKey('anchor-jump')));
    await t.pumpAndSettle();
    expect(player.seekedMs, 7200);
    expect(player.requestedPlayback, isNull);
    await t.tap(find.byKey(back));
    await t.pumpAndSettle();
    expect(player.seekedMs, 530000);
    await fixture.close(t);
  });
  testWidgets('a PDF page jump restores the previous page and reading offset', (t) async {
    final file = pdf.pdf()..rect = const Rect.fromLTWH(2010, 240, 600, 472);
    final text = [...List.filled(14, 'Read'), 'See original', ...List.filled(3, 'More')].join('\n\n');
    final api = pdf.PDFApi(
      (sheet()
            ..cards.addAll([
              note(
                'main',
                text,
                20,
                links: [
                  link(
                    'page',
                    'main',
                    'original',
                    'pdf',
                    target: {
                      'kind': 'pdf',
                      'card': 'pdf',
                      'page': 3,
                      'region': [.1, .1, .3, .2],
                    },
                  ),
                ],
              ),
              file,
            ]))
          .json(),
    );
    final doc = (await fixture.open(t, api)).currentState!.document!;
    final reader = find.byKey(const PageStorageKey('study-reader/main'));
    ScrollController controller() => t.widget<SingleChildScrollView>(reader.first).controller!;
    controller().jumpTo(controller().position.maxScrollExtent);
    await t.pumpAndSettle();
    final before = controller().offset;
    expect(before, greaterThan(0));
    await tapAt(t, hit(t, 'See original', 'original'));
    await t.tap(find.byKey(const ValueKey('anchor-jump')));
    await t.pumpAndSettle();
    expect(doc.cardById('pdf')!.page, 3);
    await t.tap(find.byKey(back));
    await t.pumpAndSettle();
    expect(doc.cardById('pdf')!.page, 2);
    expect(controller().offset, closeTo(before, .1));
    await fixture.close(t);
  });
  testWidgets('ink, cancellation, pointer movement and a second finger never follow a link', (t) async {
    final doc = (await fixture.open(t, chain())).currentState!.document!;
    final at = hit(t, 'Read Seed here', 'Seed');
    await t.tap(find.byKey(const ValueKey('study-tool-pen')));
    await t.pumpAndSettle();
    for (final kind in [ui.PointerDeviceKind.stylus, ui.PointerDeviceKind.invertedStylus]) {
      final pen = await t.startGesture(at, kind: kind);
      await pen.up();
      await t.pumpAndSettle();
      expect(find.byKey(preview), findsNothing);
    }
    await t.tap(find.byKey(const ValueKey('study-tool-select')));
    await t.pumpAndSettle();
    final cancelled = await t.startGesture(at);
    await cancelled.cancel();
    final drag = await t.startGesture(at, kind: ui.PointerDeviceKind.mouse);
    await drag.moveBy(const Offset(18, 0));
    await drag.moveTo(at);
    await drag.up();
    await t.pumpAndSettle();
    expect(find.byKey(preview), findsNothing);
    final first = await t.startGesture(at);
    final second = await t.startGesture(at + const Offset(120, 80));
    await second.moveBy(const Offset(30, 30));
    await t.pump();
    await second.up();
    await first.up();
    await t.pumpAndSettle();
    expect(find.byKey(preview), findsNothing);
    expect(find.byKey(back), findsNothing);
    expect(doc.camera.dx.abs(), lessThan(500));
    await fixture.close(t);
  });
  testWidgets('plain text uses glyph boxes and ignores whitespace', (t) async {
    await fixture.open(t, chain(format: 'text'));
    final field = t.renderObject<RenderEditable>(
      find.byElementPredicate((e) => e is RenderObjectElement && e.renderObject is RenderEditable).first,
    );
    final box = field
        .getBoxesForSelection(const TextSelection(baseOffset: 5, extentOffset: 9))
        .first
        .toRect();
    await tapAt(t, field.localToGlobal(box.center + const Offset(170, 0)));
    expect(find.byKey(preview), findsNothing);
    await tapAt(t, field.localToGlobal(box.center));
    expect(find.byKey(preview), findsOneWidget);
    await fixture.close(t);
  });

  testWidgets('two hops preserve the starting camera, zoom and return order', (t) async {
    final state = (await fixture.open(t, chain())).currentState!;
    final doc = state.document!;
    final before = doc.camera, zoom = doc.zoom;
    final seed = hit(t, 'Read Seed here', 'Seed');
    await tapAt(t, seed);
    expect(find.byKey(preview), findsOneWidget);
    expect(doc.camera, before);
    expect(find.byKey(back), findsNothing);
    await tapAt(t, seed);
    expect(find.byKey(preview), findsNothing);
    final second = doc.camera;
    expect(second.dx, lessThan(before.dx - 500));
    final growth = hit(t, 'See Growth here', 'Growth');
    await tapAt(t, growth);
    await tapAt(t, growth);
    expect(doc.camera.dx, lessThan(second.dx - 500));
    await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.bracketLeft);
    await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await t.pumpAndSettle();
    expect((doc.camera - second).distance, lessThan(.1));
    await t.tap(find.byKey(back));
    await t.pumpAndSettle();
    expect((doc.camera - before).distance, lessThan(.1));
    expect(doc.zoom, zoom);
    expect(find.byKey(back), findsNothing);
    await fixture.close(t);
  });

  testWidgets('360dp dark hover, term drawer, backlink and undoable pin', (t) async {
    final state = (await fixture.open(t, chain(), brightness: Brightness.dark)).currentState!;
    t.view.physicalSize = const Size(360, 700);
    await t.pumpAndSettle();
    final doc = state.document!, mouse = await t.createGesture(kind: ui.PointerDeviceKind.mouse);
    final before = doc.camera;
    final seed = hit(t, 'Read Seed here', 'Seed');
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(seed);
    await t.pumpAndSettle();
    expect(find.text('Read about Seed'), findsOneWidget);
    expect(doc.camera, before);
    await t.tap(find.byKey(const ValueKey('anchor-read-term')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('anchor-backlink/seed-link')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('anchor-pin')));
    await t.pumpAndSettle();
    expect(doc.cardById('side')!.rect.left, inInclusiveRange(320, 420));
    expect(doc.cards.length, 3);
    expect(doc.canUndo, isTrue);
    doc.undo();
    expect(doc.cardById('side')!.rect.left, 1820);
    await mouse.removePointer();
    expect(t.takeException(), isNull);
    await fixture.close(t);
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/widgets/coursive_markdown.dart';
import 'package:coursive/theme/tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/desk_capture.dart';
import 'support/study_canvas.dart' as fixture;

class _ViewportApi extends fixture.FixtureApi {
  _ViewportApi() : super(StudyDocument().json());
  final updates = <List>[];

  @override
  Future<dynamic> post(String path, [Object? body, Duration? timeout]) async {
    if (path.contains('/focus/')) {
      if (body is Map && body['viewport'] is List) updates.add(body['viewport'] as List);
      return {'ok': true};
    }
    return super.post(path, body, timeout);
  }
}

void main() {
  testWidgets('the device reports world coordinates after a canvas resize', (t) async {
    final api = _ViewportApi();
    final canvas = await fixture.open(t, api);
    final doc = canvas.currentState!.document!;
    expect(api.updates, isNotEmpty);
    final initial = api.updates.last;
    expect(initial[0], closeTo(-doc.camera.dx / doc.zoom, .01));
    expect(initial[1], closeTo(-doc.camera.dy / doc.zoom, .01));
    t.view.physicalSize = const Size(1200, 900);
    await t.pumpAndSettle();
    expect(api.updates.last[2], lessThan(initial[2] as num));
    expect(api.updates.last[3], lessThan(initial[3] as num));
    await fixture.close(t);
  });

  testWidgets('header focus fits portrait cards and caps compact card zoom', (
    t,
  ) async {
    final data = jsonDecode(
      File('../docs/specs/fixtures/desk-markdown-accepted.json')
          .readAsStringSync(),
    ) as Map<String, dynamic>;
    final boundary = GlobalKey();
    await loadDeskCaptureFonts(t);
    for (final (id, pinned) in [
      ('handout', false),
      ('plain', false),
      ('handout', true),
    ]) {
      final key = await fixture.open(
        t,
        fixture.FixtureApi(data),
        capture: boundary,
      );
      if (pinned) {
        await t.tap(find.byKey(const ValueKey('drawer-capsule')));
        await t.pumpAndSettle();
        await t.tap(find.byKey(const ValueKey('drawer-more')));
        await t.pumpAndSettle();
        await t.tap(find.text('钉住抽屉'));
        await t.pumpAndSettle();
      }
      final doc = key.currentState!.document!;
      final frame = find.byKey(ValueKey('study-card/$id'));
      final button = find.descendant(
        of: frame,
        matching: find.byTooltip('居中聚焦卡片'),
      );
      await t.tap(button);
      await t.pumpAndSettle();
      final rect = t.getRect(frame);
      final right = pinned
          ? t.getRect(find.byKey(const ValueKey('canvas-drawer'))).left
          : 1600.0;
      final toolbar = t.getRect(
        find.byKey(const ValueKey('study-top-navigation')),
      );
      final area = Rect.fromLTRB(
        Space.lg,
        toolbar.bottom + Space.xxxl,
        right - Space.lg,
        1100 - Space.huge,
      );
      expect(rect.center.dx, closeTo(area.center.dx, 1));
      expect(rect.center.dy, closeTo(area.center.dy, 1));
      expect(rect.top, greaterThanOrEqualTo(area.top - .01));
      expect(rect.bottom, lessThanOrEqualTo(area.bottom + .01));
      expect(rect.left, greaterThanOrEqualTo(area.left - .01));
      expect(rect.right, lessThanOrEqualTo(area.right + .01));
      expect(doc.zoom, lessThanOrEqualTo(1.25));
      if (id == 'plain') expect(doc.zoom, 1.25);
      if (id == 'handout' && !pinned) {
        await captureDeskWidget(t, boundary, 'COURSIVE_FOCUS_CAPTURE');
      }
      await fixture.close(t);
    }
  });
  testWidgets('assistant Markdown blocks remote image loads at render time', (
    t,
  ) async {
    final data = jsonDecode(
      File('../docs/specs/fixtures/desk-markdown-accepted.json')
          .readAsStringSync(),
    ) as Map<String, dynamic>;
    (data['objects'] as List).first['text'] =
        '![Preview](https://example.com/pixel.png)';
    var imageRequests = 0;
    final previous = debugNetworkImageHttpClientProvider;
    debugNetworkImageHttpClientProvider = () {
      imageRequests++;
      return HttpClient();
    };
    try {
      await fixture.open(t, fixture.FixtureApi(data));
      expect(find.byIcon(Icons.hide_image_outlined), findsWidgets);
      expect(imageRequests, 0);
      await fixture.close(t);
    } finally {
      debugNetworkImageHttpClientProvider = previous;
    }
  });
  testWidgets(
    'accepted Markdown reaches the canvas reader, scrolls and survives reload',
    (t) async {
      final data = jsonDecode(
        File('../docs/specs/fixtures/desk-markdown-accepted.json')
            .readAsStringSync(),
      ) as Map<String, dynamic>;
      expect((data['desk_decisions'] as List).single['state'], 'accepted');
      final api = fixture.FixtureApi(data);
      final boundary = GlobalKey();
      await loadDeskCaptureFonts(t);
      final key = await fixture.open(t, api, capture: boundary);
      final card = key.currentState!.document!.cards.firstWhere(
        (c) => c.id == 'handout',
      );
      expect(card.rect.size, const Size(600, 850));
      final frame = find.byKey(const ValueKey('study-card/handout'));
      final renderer = find.descendant(
        of: frame,
        matching: find.byType(CoursiveMarkdown),
      );
      expect(renderer, findsWidgets);
      final rich = t.widgetList<RichText>(
        find.descendant(of: frame, matching: find.byType(RichText)),
      );
      final spans = <TextSpan>[];
      void visit(InlineSpan span) {
        if (span is TextSpan) {
          spans.add(span);
          for (final child in span.children ?? <InlineSpan>[]) {
            visit(child);
          }
        }
      }

      for (final text in rich) {
        visit(text.text);
      }
      expect(
        spans.any(
          (s) =>
              s.toPlainText().contains('Unit one') &&
              (s.style?.fontSize ?? 0) >= 24,
        ),
        isTrue,
      );
      expect(
        spans.any(
          (s) =>
              s.toPlainText().contains('Important') &&
              s.style?.fontWeight == FontWeight.bold,
        ),
        isTrue,
      );
      final rendered = rich.map((r) => r.text.toPlainText()).join(' ');
      expect(rendered, contains('Measured evidence'));
      expect(rendered, isNot(contains('> Measured evidence')));
      expect(rendered, isNot(contains('**Important**')));
      expect(find.text('**literal**', findRichText: true), findsWidgets);
      await captureDeskWidget(t, boundary, 'COURSIVE_DESK_READER_CAPTURE');
      final scroll = t.state<ScrollableState>(
        find.descendant(of: frame, matching: find.byType(Scrollable)).first,
      );
      expect(scroll.position.maxScrollExtent, greaterThan(0));
      scroll.position.jumpTo(scroll.position.maxScrollExtent);
      await t.pumpAndSettle();
      expect(scroll.position.pixels, scroll.position.maxScrollExtent);
      expect(card.text.endsWith('End of the handout.'), isTrue);
      final saved = key.currentState!.document!.json();
      final loaded = StudyDocument.fromJson(saved);
      expect(loaded.cards.first.text, card.text);
      expect(loaded.cards.first.copy().markdownReader, isTrue);
      final old = Map.of(loaded.cards.last.json())..remove('format');
      expect(StudyCard.fromJson(old).markdownReader, isFalse);
      await fixture.close(t);
    },
  );
  testWidgets(
    'the accepted lesson opens its verified original at the recorded range',
    (t) async {
      final capture =
          Platform.environment['COURSIVE_DESK_E2E_FIXTURE'] ??
          '../docs/specs/fixtures/desk-study-workflow.json';
      final data = jsonDecode(File(capture).readAsStringSync()) as Map;
      final doc = data['document'] as Map<String, dynamic>;
      final card = (doc['objects'] as List).singleWhere(
        (c) => c['id'] == 'lesson-note',
      );
      final anchor = (card['sources'] as List).single;
      final task = doc['desk_decisions'].single['id'];
      final id = anchor['canvasId'] as String;
      final api = fixture.FixtureApi(doc);
      api.responses['${api.canvasPath(id)}/document'] = doc;
      api.responses['/api/desk/notebook/$id/drafts/$task/sources/${anchor['id']}'] =
          data['source'];
      await fixture.open(t, api, notebookId: id);
      await t.tap(find.byKey(const ValueKey('study-tool-select')));
      await t.pumpAndSettle();
      final quote = anchor['quote'] as String;
      await t.tap(find.text(quote).first);
      await t.pumpAndSettle();
      expect(find.text("${data['source']['path']} · 7–27"), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byWidgetPredicate(
            (w) => w is SelectableText && w.data == quote,
          ),
        ),
        findsOneWidget,
      );
      await fixture.close(t);
    },
  );
}

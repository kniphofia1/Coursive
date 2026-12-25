import 'dart:ui';

import 'package:coursive/core/study_reference.dart';
import 'package:coursive/features/study_canvas/anchor_graph.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/widgets/ui_fabric/fabric_parser.dart';
import 'package:coursive/features/study_canvas/study_ui_fabric_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('terms and links each require v9 regardless of earlier locked cards', () {
    for (final term in [true, false]) {
      final d = StudyDocument();
      addTearDown(d.dispose);
      d.cards.add(StudyCard(id: 'lock', type: 'text', layer: 'main',
          rect: const Rect.fromLTWH(0, 0, 100, 100), positionLocked: true));
      expect(d.json()['version'], 8);
      d.cards.add(StudyCard(id: 'source', type: 'text', layer: 'main',
          rect: const Rect.fromLTWH(0, 160, 100, 100),
          termScope: term ? 'space' : '', termSlug: term ? 'word' : '',
          anchorLinks: term ? const [] : const [{'future': 1}]));
      expect(d.json()['version'], 9);
    }
  });

  test('Fabric state and UTF-16 anchor links survive the same Markdown save', () {
    const source = '🌱 word\n~~~ui:steps\n1. Unit | Definition\n~~~';
    final link = {
      'id': 'definition',
      'source': {'kind': 'text', 'card': 'a', 'start': 3, 'end': 7, 'quote': 'word'},
      'target': {'kind': 'card', 'card': 't'},
      'relation': 'define',
      'preview': 'Word',
    };
    final card = StudyCard(
      id: 'a', layer: 'main', type: 'text', format: 'markdown',
      rect: const Rect.fromLTWH(0, 0, 360, 220),
      text: source, anchorLinks: [link], responses: {'0': 'answer'},
    );
    final hash = fabricBlocks(source).single.hash;
    CanvasCardFabricStateStore(card, () {}).write('a', hash, 'steps', '1');
    final saved = StudyCard.fromJson(card.json());
    expect(saved.text, source);
    expect(saved.anchorLinks.single, link);
    expect(CanvasCardFabricStateStore(saved, () {}).snapshot('a', hash)['steps'], '1');
    final point = Locator.read(link['source'])!;
    expect(point.relocate(saved.text)!.start, 3);
    saved.text = 'prefix 🌱 word';
    expect(saved.json()['responses'], {'0': 'answer'});
    expect(saved.anchorLinks.single, link);
    expect(point.relocate(saved.text)!.start, 10);
  });

  test('foreign fields survive but cannot change the typed navigation target', () {
    final raw = {
      'card':'t', 'kind':'card', 'page':99, 'start':'future', 'from_ms':-1, 'region':'future'
    };
    final l = Locator.read(raw)!;
    expect(l.json(),raw);
    expect(l.start,0);
    expect(l.page,0);
    expect(l.fromMs,0);
    expect(l.region,isNull);
  });
  test('all locators round trip and stale UTF-16 offsets never guess', () {
    final text = {
      'kind': 'text',
      'card': 'a',
      'start': 0,
      'end': 2,
      'quote': '🌱',
      'future': 42,
    };
    for (final raw in <Map>[
      text,
      {
        'kind': 'pdf',
        'card': 'p',
        'page': 1,
        'region': [.5, .5, .2, .3],
      },
      {'kind': 'media', 'card': 'l', 'from_ms': 0, 'to_ms': 1},
      {'kind': 'quiz_item', 'card': 'q', 'item_index': 0},
      {'kind': 'card', 'card': 'c'},
    ]) {
      expect(Locator.read(raw)!.json(), raw);
    }
    final l = Locator.read(text)!;
    expect(l.relocate('x🌱')!.start, 1);
    expect(l.relocate('x🌱🌱'), isNull);
    expect(l.relocate('lost'), isNull);
    expect(
      Locator.read({...text, 'quote': '', 'end': 1})!.relocate('🌱'),
      isNull,
    );
    expect(
      Locator.read({
        'kind': 'pdf',
        'card': 'p',
        'page': 1,
        'region': [.9, 0, .2, 1],
      }),
      isNull,
    );
    expect(
      Locator.read({'kind': 'media', 'card': 'l', 'from_ms': 1, 'to_ms': 1}),
      isNull,
    );
  });
  test('v9 keeps future data, undo copies and derived asides without duplicate writes', () {
    final link = {
      'id': 'e',
      'source': {
        'kind': 'text',
        'card': 'a',
        'start': 0,
        'end': 2,
        'quote': 'ab',
        'ext': 42,
      },
      'target': {'kind': 'card', 'card': 't'},
      'relation': 'define',
      'preview': 'Term',
      'unknown': true,
    };
    final d = StudyDocument();
    addTearDown(d.dispose);
    StudyCard card(String id) => StudyCard(
      id: id,
      type: 'text',
      layer: 'main',
      rect: const Rect.fromLTWH(0, 0, 300, 220),
    );
    d.cards.addAll([
      StudyCard.fromJson({
        ...card('a').json(),
        'text': 'abc',
        'responses': {'0': 'original answer'},
        'anchor_links': [
          link,
          {'future': 1},
        ],
      }),
      StudyCard.fromJson({
        ...card('t').json(),
        'term_scope': 'space',
        'term_slug': 'word',
      }),
      StudyCard.fromJson({
        ...card('old').json(),
        'generation': 'markdown-annotation',
        'sources': [
          StudyAnchor(
            id: 'src',
            objectId: 'a',
            kind: 'text',
            start: 0,
            end: 1,
            quote: 'a',
          ).json(),
        ],
      }),
    ]);
    final raw = d.json();
    expect(raw['version'], 9);
    for (var version = 3; version < 9; version++) {
      final legacy = StudyDocument.fromJson({...raw, 'version': version});
      addTearDown(legacy.dispose);
      expect(legacy.json()['version'], 9);
      expect(legacy.cards.first.anchorLinks.first, link);
      expect(legacy.cards[1].termSlug, 'word');
    }
    final decoded = StudyDocument.fromJson(raw);
    addTearDown(decoded.dispose);
    final graph = AnchorGraph(decoded.cards);
    expect(graph.outgoing('a'), hasLength(2));
    expect(graph.backlinks('old').single.legacy, isTrue);
    expect(graph.backlinks('t').single.json(), link);
    expect(decoded.cards.first.copy().anchorLinks, [
      link,
      {'future': 1},
    ]);
    expect(decoded.cards.first.copy(id: 'dup').anchorLinks, isEmpty);
    expect(decoded.cards.last.json(), isNot(contains('anchor_links')));
    expect(decoded.json()['objects'][0]['anchor_links'], [
      link,
      {'future': 1},
    ]);
    expect(decoded.json()['objects'][0]['responses'], {'0': 'original answer'});
    expect(decoded.cards.first.copy().responses, {'0': 'original answer'});
    expect(decoded.cards[1].copy().termSlug, 'word');
  });
  test('new routes preserve encoded words and reject invalid locators', () {
    for (final uri in [
      'coursive://card/a',
      'coursive-app://term/course/%E8%AF%8D',
      'coursive://quiz/id?q=0',
    ]) {
      expect((CoursiveRef.parse(uri) as LibraryRef).uri.toString(), uri);
    }
    for (final uri in [
      'coursive://term/s',
      'coursive://card/',
      'coursive://card/a%2Fb',
      'coursive://quiz/id?q=-1',
      'coursive://quiz/id?q=2&q=1',
    ]) {
      expect(CoursiveRef.parse(uri), isNull, reason: uri);
    }
  });
}

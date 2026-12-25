import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';

import 'package:coursive/features/study_canvas/study_document.dart';

StudyStroke stroke(
  String id,
  double pressure, {
  StudyBrush? brush,
  String anchor = '',
}) => StudyStroke(
  id: id,
  layer: 'main',
  anchor: anchor,
  color: 0xff111111,
  width: 20,
  brush: brush,
  points: [
    InkPoint(const Offset(10, 50), pressure),
    InkPoint(const Offset(100, 50), pressure),
  ],
);
List<Offset> region(double y) => [
  Offset(30, y),
  Offset(80, y),
  Offset(80, y + 2),
  Offset(30, y + 2),
];
void main() {
  test('closed lasso includes exact edge contact and rejects empty bounding-box corners', () {
    final card = StudyCard(id: 'card', type: 'text', layer: 'main',
        rect: const Rect.fromLTRB(20, 20, 40, 40));
    bool hit(List<Offset> points) {
      final path = Path()..addPolygon(points, true);
      return card.touchesLasso(points, path, path.getBounds());
    }
    List<Offset> box(Rect r) => [r.topLeft, r.topRight, r.bottomRight, r.bottomLeft];
    expect(hit(box(const Rect.fromLTRB(5, 5, 20, 20))), isTrue);
    expect(hit(box(const Rect.fromLTRB(22, 5, 28, 20))), isTrue);
    expect(hit(box(const Rect.fromLTRB(22, 5, 28, 19.999))), isFalse);
    expect(hit(box(const Rect.fromLTRB(23, 23, 27, 27))), isTrue);
    expect(hit(box(const Rect.fromLTRB(0, 0, 60, 60))), isTrue);
    // Only the straight edge from last to first touches the card.
    expect(hit(const [Offset(0, 40), Offset(0, 0), Offset(40, 0)]), isTrue);
    expect(hit(const [Offset.zero, Offset(50, 0), Offset(50, 10),
      Offset(10, 10), Offset(10, 50), Offset(0, 50)]), isFalse);
    card.rotation = .75;
    final corner = card.visualBounds.topLeft;
    expect(hit(box(Rect.fromLTWH(corner.dx, corner.dy, 2, 2))), isFalse);
  });

  test('legacy paged PDF source anchors retain a persistable PDF kind', () {
    final anchor = StudyAnchor.fromJson({
      'id': 'object-page',
      'objectId': 'page',
      'kind': 'pdfdoc',
      'page': 3,
    });
    expect(anchor.json()['kind'], 'pdf');
    expect(anchor.page, 3);
    expect(anchor.objectId, 'page');
  });
  test('a concave lasso selects whole gestures only where ink meets it', () {
    StudyStroke dot(String id, Offset point, {String? gesture}) => StudyStroke(
      id: id,
      layer: 'main',
      width: 2,
      color: 0xff111111,
      gesture: gesture,
      points: [InkPoint(point, 1)],
    );
    final d = StudyDocument()
      ..strokes = [
        dot('inside', const Offset(8, 8), gesture: 'one'),
        dot('outside-piece', const Offset(80, 80), gesture: 'one'),
        dot('in-cutout', const Offset(40, 40)),
        stroke('crosses', 1),
      ];
    expect(
      d.strokesInPolygon(const [
        Offset(0, 0),
        Offset(60, 0),
        Offset(60, 18),
        Offset(18, 18),
        Offset(18, 60),
        Offset(0, 60),
      ]),
      {'inside', 'outside-piece', 'crosses'},
    );
  });
  test('painted outline selects pressure-dependent width, caps and dots', () {
    final d = StudyDocument()
      ..strokes = [stroke('wide', 1, brush: const StudyBrush(pressure: 1))];
    expect(d.strokesInPolygon(region(57)), {'wide'});
    d.strokes = [stroke('thin', 0, brush: const StudyBrush(pressure: 1))];
    expect(d.strokesInPolygon(region(57)), isEmpty);
    expect(d.strokesInPolygon(region(49)), {'thin'});
    d.strokes = [stroke('cap', 1)];
    expect(
      d.strokesInPolygon([
        const Offset(1, 47),
        const Offset(4, 47),
        const Offset(4, 53),
        const Offset(1, 53),
      ]),
      {'cap'},
    );
  });
  test('mixed image and attached ink rotate once, round trip and undo', () {
    final d = StudyDocument()
      ..cards = [
        StudyCard(
          id: 'image',
          type: 'image',
          layer: 'main',
          rect: const Rect.fromLTWH(10, 20, 100, 200),
        ),
      ]
      ..strokes = [stroke('ink', 1, anchor: 'image')];
    final original = d.strokes.single.points.first.p;
    d.rotateSelection({'image'}, {'ink'}, Offset.zero);
    expect(d.cards.single.rect, const Rect.fromLTWH(-220, 10, 200, 100));
    expect(d.cards.single.quarterTurns, 1);
    expect(d.strokes.single.points.first.p, const Offset(-50, 10));
    final restored = StudyDocument.fromJson(d.json());
    expect(restored.cards.single.quarterTurns, 1);
    expect(restored.json()['version'], 4);
    d.undo();
    expect(d.strokes.single.points.first.p, original);
    expect(d.cards.single.quarterTurns, 0);
    d.redo();
    expect(d.cards.single.quarterTurns, 1);
    for (var i = 0; i < 3; i++) {
      d.rotateSelection({'image'}, {'ink'}, Offset.zero);
    }
    expect(d.cards.single.quarterTurns, 0);
    expect(d.strokes.single.points.first.p, original);
  });
  test('unsupported or locked selection does not partially rotate', () {
    final d = StudyDocument()
      ..cards = [
        StudyCard(
          id: 'video',
          type: 'video',
          layer: 'main',
          rect: const Rect.fromLTWH(0, 0, 200, 150),
        ),
      ]
      ..strokes = [stroke('ink', 1)];
    expect(d.canRotateSelection({'video'}, {'ink'}), true);
    d.rotateSelection({'video'}, {'ink'}, Offset.zero, radians: .51);
    final saved = StudyDocument.fromJson(d.json());
    expect(saved.cards.single.rotation, closeTo(.51, 1e-10));
    expect(saved.json()['version'], 6);
    expect(
      saved.cards.single.containsWorld(saved.cards.single.rect.center),
      true,
    );
    d.undo();
    d.layers.first.locked = true;
    d.rotateSelection({'video'}, {'ink'}, Offset.zero);
    expect(d.cards.single.rotation, 0);
    expect(d.cards.single.quarterTurns, 0);
    d.cards = [
      StudyCard(
        id: 'image',
        type: 'image',
        layer: 'main',
        rect: const Rect.fromLTWH(0, 0, 200, 150),
      ),
    ];
    d.layers.first.locked = true;
    expect(d.canRotateSelection({'image'}, {'ink'}), false);
  });
}

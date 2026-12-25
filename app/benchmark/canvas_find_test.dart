import 'package:coursive/features/study_canvas/canvas_card_search.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

class _MeasuredBlock extends StudyBlock {
  _MeasuredBlock(this.read, String content)
    : super(type: 'paragraph', text: content);
  final VoidCallback read;
  @override
  String get plainText {
    read();
    return super.plainText;
  }
}

void main() {
  test('generated answers are read only for visible previews or body searches', () {
    final doc = StudyDocument();
    addTearDown(doc.dispose);
    var reads = 0;
    for (var i = 0; i < 1000; i++) {
      doc.cards.add(
        StudyCard(
          id: 'n$i',
          title: '知识卡 $i',
          layer: 'main',
          type: 'knowledge',
          rect: Rect.fromLTWH(i * 400, 100, 380, 240),
          blocks: [
            for (var j = 0; j < 12; j++)
              _MeasuredBlock(
                () => reads++,
                '频谱和相位。Lecture notes. ' * 5 + ' Entry $i-$j',
              ),
          ],
        ),
      );
    }
    var titleReads = 0, bodyReads = 0;
    for (final query in ['知识卡', 'entry 507-3']) {
      final search = CanvasCardSearch(doc, (card) => card.title);
      final micros = <int>[];
      var first = 0;
      reads = 0;
      for (var i = 0; i < 35; i++) {
        final watch = Stopwatch()..start();
        final results = search.find(query);
        final previews = results.take(7).map((hit) => hit.snippet).toList();
        watch.stop();
        if (i == 0) first = watch.elapsedMicroseconds;
        if (i >= 5) micros.add(watch.elapsedMicroseconds);
        if (query == '知识卡') {
          expect(results, hasLength(1000));
          expect(previews, hasLength(7));
        } else {
          expect(results.single.id, 'n507');
          expect(previews.single, contains('Entry 507-3'));
        }
      }
      micros.sort();
      debugPrint(
        'FEEL generated query="$query" first=${first}us p50=${micros[14]}us p95=${micros[28]}us reads=$reads',
      );
      if (query == '知识卡') {
        titleReads = reads;
      } else {
        bodyReads = reads;
        doc.cards[507].blocks[3].text = 'New theorem';
        doc.changed();
        expect(search.find(query), isEmpty);
        expect(search.find('new theorem').single.id, 'n507');
      }
    }
    expect(titleReads, lessThanOrEqualTo(35 * 7 * 12));
    expect(bodyReads, lessThanOrEqualTo(1000 * 12));
  });
  test('local find across 2000 offscreen cards', () {
    final doc = StudyDocument();
    addTearDown(doc.dispose);
    final text = '连续时间信号与频域变换。Lecture notes. ' * 48;
    for (var i = 0; i < 2000; i++) {
      doc.cards.add(
        StudyCard(
          id: 'c$i',
          type: 'text',
          title: '课堂讲义 $i',
          text: '$text Part $i',
          layer: 'main',
          rect: Rect.fromLTWH(i * 400.0, 300, 320, 240),
        ),
      );
    }
    for (final (query, count) in [
      ('', 2000),
      ('讲义', 2000),
      ('part 1586', 1),
      ('lecTURE', 2000),
      ('变换 Lecture', 0),
      ('不匹配', 0),
    ]) {
      final search = CanvasCardSearch(doc, (card) => card.title);
      var first = 0;
      final micros = <int>[];
      final watch = Stopwatch();
      for (var trial = 0; trial < 35; trial++) {
        watch
          ..reset()
          ..start();
        final result = search.find(query);
        final previews = result.take(7).map((hit) => hit.snippet).toList();
        watch.stop();
        if (trial == 0) first = watch.elapsedMicroseconds;
        expect(result, hasLength(count));
        expect(previews.length, count.clamp(0, 7));
        if (trial >= 5) micros.add(watch.elapsedMicroseconds);
      }
      micros.sort();
      debugPrint(
        'FEEL find query="$query" hits=$count first=${first}us p50=${micros[14]}us p95=${micros[28]}us',
      );
    }
  });
}

import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:coursive/features/study_canvas/study_citations.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/export/export_snapshot.dart';
import 'package:coursive/features/export/markdown_exporter.dart';
import 'package:coursive/widgets/ui_fabric/fabric_fallback.dart';

void main() {
  final cases = jsonDecode(
    File('../docs/specs/fixtures/ui-fabric/cases.json').readAsStringSync(),
  ) as List;
  for (final c in cases) {
    test('portable Markdown ${c['name']}', () {
      expect(portableFabricMarkdown(c['markdown']), c['plain']);
      expect(MarkdownExporter.portableText(c['markdown']), c['plain']);
      expect(studyPlainAnswer(c['markdown']), c['plain']);
    });
  }
  test(
    'literal markers in ordinary code survive copying a grounded answer',
    () {
      const code = '````dart\r\n```ui:steps\r\n[[e:e1]]\r\n```\r\n````';
      expect(studyPlainAnswer('Example[[e:e2]]\n$code'), 'Example\n$code');
    },
  );
  test(
    'selection export excludes component state and lowers conversations',
    () async {
      const md =
          '```ui:steps\n1. name | body\n```\n```ui:actions\n- ask: secret\n```';
      final doc = StudyDocument()
        ..cards.add(
          StudyCard(
            id: 'c',
            type: 'text',
            text: md,
            conversationId: 'turn',
            layer: 'main',
            responses: {'_ui.0123456789abcdef.steps': 'private'},
            rect: const Rect.fromLTWH(0, 0, 300, 220),
          ),
        );
      final snapshot = await ExportSnapshot.capture(
        doc,
        canvasId: 'canvas',
        title: 'Title',
        selection: {'c'},
        ink: {},
        asset: (_) async => throw StateError('unexpected asset'),
        conversation: (_) async => {
          'turns': [
            {'answer': md},
          ],
        },
      );
      final text = snapshot.cards.single.markdown;
      expect('**name**: body'.allMatches(text), hasLength(2));
      for (final s in ['private', 'ui:', 'secret']) {
        expect(text, isNot(contains(s)));
      }
    },
  );
}

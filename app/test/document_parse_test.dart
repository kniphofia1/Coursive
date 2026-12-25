import 'package:coursive/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart' show sheet;
import 'support/study_pdf.dart' as pdf;

class _Parser extends pdf.PDFApi {
  _Parser() : super((sheet()..cards.add(pdf.pdf())).json());
  Map? origin;
  int approvals = 0;
  bool denied = false, cloud = false, wrongPage = false, approvedAll = false;
  @override
  Future<dynamic> post(String path, [Object? body, Duration? timeout]) async {
    if (path.endsWith('/document-parse')) {
      origin = body as Map;
      return {'id': 'task'};
    }
    expect(path, endsWith('/document-parse/task'));
    final map = body as Map;
    expect(map['challenge'], 'approval-$approvals');
    if (map['all_pages'] == true) {
      approvedAll = true;
    } else {
      expect(map, {'challenge': 'approval-$approvals'});
    }
    approvals++;
    return {'approved': true};
  }

  @override
  Future<dynamic> studyMediaTask(String id, String task) async {
    expect(task, 'task');
    if (cloud && !approvedAll && approvals < 2) {
      return {
        'state': 'running',
        'review': {
          'challenge': 'approval-$approvals',
          'mode': 'flash',
          'destination': 'https://example.test/page',
          'page': 2,
          'bytes': approvals * 10,
        },
      };
    }
    return {
      'state': 'done',
      'result': {
        'origin_anchor': origin,
        'pages': [
          for (int i = origin!['first_page']; i <= origin!['last_page']; i++)
            {
              'page': wrongPage ? i + 1 : i,
              'markdown': 'formula $i\n\n|x|y|\n|-|-|\n|1|2|',
            },
        ],
      },
    };
  }

  @override
  Future<dynamic> cancelStudyMedia(String id, String task) async {
    denied = true;
  }
}

Future<void> _convert(WidgetTester t, {String? pages}) async {
  await t.tap(find.byTooltip(l10n.studyCardMore).first);
  await t.pumpAndSettle();
  await t.tap(find.text(l10n.studyConvertMarkdown));
  await t.pumpAndSettle();
  if (pages != null) await t.enterText(find.byType(TextField).last, pages);
  await t.tap(find.text(l10n.studyParseStart));
  await t.pumpAndSettle();
}

void main() {
  testWidgets(
    'multi-page Markdown preserves page order and source links on reopen',
    (t) async {
      final api = _Parser();
      final key = await fixture.open(t, api);
      await _convert(t, pages: '1-3');
      final d = key.currentState!.document!;
      expect(d.cards, hasLength(2));
      final card = d.cards.last;
      expect(card.markdownReader, isTrue);
      expect(card.text, contains('|1|2|'));
      expect(
        card.text.indexOf('formula 1'),
        lessThan(card.text.indexOf('formula 3')),
      );
      expect(card.sources.map((e) => e.page), [1, 2, 3]);
      expect(card.originAnchor!.source, d.cards.first.source);
      expect(d.connections.single.from, d.cards.first.id);
      expect(d.connections.single.to, card.id);
      await key.currentState!.flush();
      await fixture.close(t);
      final reopened = await fixture.open(t, api);
      expect(reopened.currentState!.document!.cards.last.originAnchor!.last, 3);
      await t.tap(find.byTooltip(l10n.studyBackToPassage).first);
      await t.pumpAndSettle();
      await t.tap(find.text(l10n.studySourcePage(3)).last);
      await t.pumpAndSettle();
      expect(reopened.currentState!.document!.cards.first.page, 3);
      await fixture.close(t);
    },
  );
  testWidgets(
    'cancel at upload review cancels the job without adding any card',
    (t) async {
      final api = _Parser()..cloud = true;
      final key = await fixture.open(t, api);
      await _convert(t);
      expect(api.origin!['first_page'], 2);
      expect(api.origin!['last_page'], 2);
      await t.tap(find.text(l10n.studyParseApprove));
      await t.pumpAndSettle();
      expect(find.text(l10n.studyParseUpload), findsOneWidget);
      await t.tap(find.text(l10n.commonCancel));
      await t.pumpAndSettle();
      expect(api.denied, isTrue);
      expect(api.approvals, 1);
      expect(key.currentState!.document!.cards, hasLength(1));
      await fixture.close(t);
    },
  );
  testWidgets(
    'out-of-order results cannot write and successful conversion undoes as a unit',
    (t) async {
      final api = _Parser()..wrongPage = true;
      final key = await fixture.open(t, api);
      await _convert(t);
      final d = key.currentState!.document!;
      expect(d.cards, hasLength(1));
      api.wrongPage = false;
      await _convert(t);
      expect(d.cards, hasLength(2));
      d.undo();
      expect(d.cards.single.type, 'pdfdoc');
      expect(d.connections, isEmpty);
      await fixture.close(t);
    },
  );
  testWidgets(
    'header button opens dialog with page presets and formatted cloud review',
    (t) async {
      final api = _Parser()..cloud = true;
      await fixture.open(t, api);
      await t.tap(find.byTooltip(l10n.studyConvertMarkdown).first);
      await t.pumpAndSettle();
      expect(find.text(l10n.studyParseSummarySingle(2)), findsOneWidget);
      await t.tap(find.text(l10n.studyParsePresetAll(3)));
      await t.pumpAndSettle();
      expect(find.text(l10n.studyParseSummaryRange(1, 3, 3)), findsOneWidget);
      await t.tap(find.text(l10n.studyParseStart));
      await t.pumpAndSettle();
      expect(find.text('MinerU · ${l10n.mineruModeLite}'), findsOneWidget);
      expect(find.text(l10n.studyParseSizeLabel), findsNothing);
      await t.tap(find.text(l10n.studyParseApprove));
      await t.pumpAndSettle();
      expect(find.text(l10n.studyParseSizeLabel), findsOneWidget);
      await t.tap(find.text(l10n.commonCancel));
      await t.pumpAndSettle();
      expect(api.denied, isTrue);
      await fixture.close(t);
    },
  );
  testWidgets(
    'approve all pages sends all_pages once and completes multi-page conversion',
    (t) async {
      final api = _Parser()..cloud = true;
      final key = await fixture.open(t, api);
      await t.tap(find.byTooltip(l10n.studyConvertMarkdown).first);
      await t.pumpAndSettle();
      await t.tap(find.text(l10n.studyParsePresetAll(3)));
      await t.pumpAndSettle();
      await t.tap(find.text(l10n.studyParseStart));
      await t.pumpAndSettle();
      await t.tap(find.text(l10n.studyParseApproveAll(3)));
      await t.pumpAndSettle();
      expect(api.approvedAll, isTrue);
      expect(api.approvals, 1);
      expect(key.currentState!.document!.cards, hasLength(2));
      await fixture.close(t);
    },
  );
}

import 'package:flutter/material.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/practice/quiz.dart';
import 'support/study_canvas.dart' as fixture;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:coursive/core/api.dart';
import 'package:coursive/core/app_state.dart';
import 'package:coursive/core/daemon_service.dart';
import 'package:coursive/features/assistant/assistant_controller.dart';
import 'package:coursive/features/assistant/assistant_presentation.dart';
import 'package:coursive/features/practice/inline_practice.dart';
import 'package:coursive/theme/prefs.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ChatApi extends Api {
  _ChatApi() : super('http://127.0.0.1', 'synthetic');

  final prompts = <String>[];

  @override
  Stream<Map<String, dynamic>> sse(
    String path, {
    String method = 'GET',
    Object? body,
  }) async* {
    expect(path, '/agent/chat');
    expect(method, 'POST');
    prompts.add((body as Map)['message'] as String);
  }
}

class _PracticeApp extends AppState {
  _PracticeApp(this.client) : super(DaemonService());

  final Api client;

  @override
  Api get api => client;
}

Map<String, dynamic> _quiz() => {
      'id': 'z1',
      'title': '傅里叶变换自测',
      'lecture_id': 'L1',
      'difficulty': 'medium',
      'count': 2,
      'attempts': 0,
      'questions': [
        {
          'stem': '矩形脉冲的频谱是？',
          'topic': '典型信号',
          'hint': '想想时域有限宽度对应什么',
          'options': [
            {'text': 'sinc 函数', 'rationale': '矩形窗的傅里叶变换'},
            {'text': '冲激函数', 'rationale': '那是直流信号的频谱'},
          ],
          'answer': 0,
          'ref': 'coursive://lecture/L1?t=120',
        },
        {
          'stem': '时域卷积对应频域的？',
          'topic': '性质',
          'options': [
            {'text': '相乘', 'rationale': '卷积定理'},
            {'text': '相加', 'rationale': '相加对应线性'},
          ],
          'answer': 0,
          'ref': 'coursive://slide/L1/3',
        },
      ],
    };

void main() {
  for (final kind in ['short_answer', 'flashcard']) {
    testWidgets('start at a quiz item and reveal before self-assessing $kind', (t) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await UiPrefs.load();
      final quiz = _quiz();
      final item = quiz['questions'][1] as Map;
      item['kind'] = kind;
      item['reference_points'] = ['point one', 'point two'];
      await t.pumpWidget(ChangeNotifierProvider.value(
        value: prefs,
        child: MaterialApp(home: Scaffold(body: InlinePractice(
          quizId:'z1',initialItem:1,fetch:(method,path,[value])async=>quiz,
        ))),
      ));
      await t.pumpAndSettle();
      expect(find.text('2 / 2'),findsOneWidget);
      expect(find.byType(TextField),kind=='short_answer'?findsOneWidget:findsNothing);
      await t.sendKeyEvent(LogicalKeyboardKey.digit1);
      expect(find.text('已掌握'),findsNothing);
      if(kind=='short_answer')await t.enterText(find.byType(TextField),'my attempt');
      await t.tap(find.text('查看参考要点'));
      await t.pumpAndSettle();
      expect(find.text('• point one'),findsOneWidget);
      await t.ensureVisible(find.text('已掌握'));
      await t.tap(find.text('已掌握'));
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('下一题'));
      await t.tap(find.text('下一题'));
      await t.pumpAndSettle();
      expect(find.text('1 / 2'),findsOneWidget);
      expect(find.text('矩形脉冲的频谱是？'), findsOneWidget);
      expect(find.text('查看参考要点'),findsNothing);
    });
  }

  for (final item in [-1, 2, 900]) {
    testWidgets('stale quiz link falls back to question one (item $item)', (t) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await UiPrefs.load();
      await t.pumpWidget(ChangeNotifierProvider.value(
        value: prefs,
        child: MaterialApp(home: Scaffold(body: InlinePractice(
          quizId: 'z1', initialItem: item, fetch: (method, path, [value]) async => _quiz(),
        ))),
      ));
      await t.pumpAndSettle();
      expect(find.text('1 / 2'), findsOneWidget);
      expect(find.text('矩形脉冲的频谱是？'), findsOneWidget);
    });
  }

  testWidgets('switching quiz anchors keeps the same attempt and answers', (t) async {
    SharedPreferences.setMockInitialValues({});
    final prefs=await UiPrefs.load();
    var reads = 0;
    Future<void> show(int item) async {
      await t.pumpWidget(ChangeNotifierProvider.value(value:prefs,child:MaterialApp(home:Scaffold(
        body:InlinePractice(quizId:'z1',initialItem:item,fetch:(method,path,[value])async {
          reads++;
          return _quiz();
        })))));
      await t.pumpAndSettle();
    }
    await show(0);
    await t.tap(find.text('冲激函数'));
    await t.pumpAndSettle();
    await show(1);
    expect(find.text('时域卷积对应频域的？'),findsOneWidget);
    await show(0);
    expect(find.text('你的选择'),findsOneWidget);
    expect(reads,1);
  });

  testWidgets('a drill anchor opens the specified native quiz item', (t) async {
    final doc = StudyDocument()..zoom = 1..camera = Offset.zero;
    doc.cards.addAll([
      StudyCard(id:'main', type:'text', layer:'main', text:'Review', format:'markdown',
        rect:const Rect.fromLTWH(140,250,400,210), anchorLinks:[
          {'id':'try','relation':'drill','preview':'Check your understanding',
           'source':{'kind':'text','card':'main','quote':'Review','start':0,'end':6},
           'target':{'kind':'quiz_item','card':'exam','item_index':1}},
        ]),
      StudyCard(id:'exam',type:'practice',layer:'main',rect:const Rect.fromLTWH(1900,240,540,480),
        title:'Practice',generation:'desk-quiz',documentId:'z1',
        blocks:[StudyBlock(type:'exercise'),StudyBlock(type:'exercise')]),
    ]);
    final api=fixture.FixtureApi(doc.json())..responses['/api/quizzes/z1']=_quiz();
    final app=_PracticeApp(api);
    SharedPreferences.setMockInitialValues({});
    final prefs=await UiPrefs.load();
    await fixture.open(t,api,wrap:(child)=>ChangeNotifierProvider.value(value:prefs,
      child:ChangeNotifierProvider<AppState>.value(value:app,child:child)));
    final text=find.byWidgetPredicate((w)=>w is RichText && w.text.toPlainText()=='Review');
    await t.tapAt(t.getTopLeft(text.first)+const Offset(20,10));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('anchor-jump')));
    await t.pumpAndSettle();
    expect(find.text('时域卷积对应频域的？'),findsOneWidget);
    await fixture.close(t);
  });
  testWidgets('an external practice card opens the native quiz', (t) async {
    final doc = StudyDocument();
    doc.cards.add(StudyCard(id:'exam',type:'practice',layer:'main',rect:const Rect.fromLTWH(50,50,540,480),
      title:'Reading practice',generation:'desk-quiz',documentId:'z1'));
    final api=fixture.FixtureApi(doc.json());
    api.responses['/api/quizzes/z1']=_quiz();
    final app=_PracticeApp(api);
    await fixture.open(t,api,wrap:(child)=>ChangeNotifierProvider<AppState>.value(value:app,child:child));
    final quiz=find.byKey(const ValueKey('native-quiz/z1'));
    expect(quiz,findsOneWidget);
    expect(t.widget<QuizCard>(quiz).quiz.id,'z1');
    await fixture.close(t);
  });
  testWidgets('answer, reveal, finish and retry mistakes', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await UiPrefs.load();
    await tester.binding.setSurfaceSize(const Size(900, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final posted = <Object?>[];
    Future<dynamic> fetch(String method, String path, [Object? body]) async {
      if (method == 'POST') {
        posted.add(body);
        return {
          'attempt': {'correct': 1, 'total': 2},
          'best': {'correct': 1, 'total': 2},
        };
      }
      return _quiz();
    }

    await tester.pumpWidget(ChangeNotifierProvider.value(
      value: prefs,
      child: MaterialApp(home: Scaffold(body: InlinePractice(quizId: 'z1', fetch: fetch))),
    ));
    await tester.pumpAndSettle();
    expect(find.text('1 / 2'), findsOneWidget);

    // Next is disabled until an answer is chosen.
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, '下一题')).onPressed, isNull);
    await tester.tap(find.text('提示'));
    await tester.pump();
    expect(find.text('想想时域有限宽度对应什么'), findsOneWidget);

    await tester.tap(find.text('冲激函数'));
    await tester.pumpAndSettle();
    expect(find.text('你的选择'), findsOneWidget);
    expect(find.text('正确答案'), findsOneWidget);
    expect(find.text('矩形窗的傅里叶变换'), findsOneWidget); // rationales revealed
    expect(find.text('查看出处'), findsOneWidget);

    await tester.tap(find.text('下一题'));
    await tester.pumpAndSettle();
    expect(find.text('2 / 2'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
    await tester.pumpAndSettle();
    expect(find.text('正确答案'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(posted.single, isA<Map>().having((m) => m['answers'], 'answers', [1, 0]));
    expect(find.textContaining('最好成绩 1/2'), findsOneWidget);
    expect(find.text('按知识点'), findsOneWidget);

    await tester.tap(find.text('重做错题 1'));
    await tester.pumpAndSettle();
    expect(find.text('1 / 1'), findsOneWidget);
    expect(find.text('矩形脉冲的频谱是？'), findsOneWidget);
    await tester.tap(find.text('sinc 函数'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.text('重做完成'), findsOneWidget);
    expect(posted, hasLength(1)); // retakes are not recorded
  });

  testWidgets(
    'practice explanation uses a root sheet and keeps the current answer',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await UiPrefs.load();
      final api = _ChatApi();
      final owner = _PracticeApp(api);
      final screen = ScreenContext();
      final players = PlayerHub();
      final assistant = AssistantController(owner, screen, players);
      addTearDown(() {
        assistant.dispose();
        screen.dispose();
        players.dispose();
        owner.dispose();
        prefs.dispose();
      });
      await tester.binding.setSurfaceSize(const Size(900, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final root = GlobalKey<NavigatorState>();
      final tab = GlobalKey<NavigatorState>();

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: prefs),
            ChangeNotifierProvider.value(value: assistant),
          ],
          child: MaterialApp(
            navigatorKey: root,
            builder: (_, child) => Provider<AssistantViewBuilder>.value(
              value: (placement) {
                expect(placement, AssistantPlacement.embedded);
                return Builder(builder: (context) => TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('关闭助手'),
                ));
              },
              child: child!,
            ),
            home: Navigator(
              key: tab,
              onGenerateRoute: (_) => MaterialPageRoute(
                builder: (_) => Scaffold(body: InlinePractice(
                  quizId: 'z1',
                  fetch: (_, _, [_]) async => _quiz(),
                )),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('冲激函数'));
      await tester.pumpAndSettle();
      final explain = find.text('讲解');
      expect(explain, findsOneWidget);

      owner.agent = {'state': 'starting'};
      await tester.tap(explain);
      await tester.pumpAndSettle();
      expect(find.text('助手还没有就绪'), findsOneWidget);
      expect(api.prompts, isEmpty);
      expect(root.currentState!.canPop(), isFalse);

      owner.agent = {'state': 'ready'};
      await tester.tap(explain);
      await tester.pumpAndSettle();
      expect(root.currentState!.canPop(), isTrue);
      expect(tab.currentState!.canPop(), isFalse);
      expect(api.prompts.single, contains('矩形脉冲的频谱是？'));
      await tester.tap(find.text('关闭助手'));
      await tester.pumpAndSettle();
      expect(find.text('1 / 2'), findsOneWidget);
      expect(find.text('你的选择'), findsOneWidget);
      expect(root.currentState!.canPop(), isFalse);

      await tester.tap(explain);
      await tester.pumpAndSettle();
      expect(find.text('关闭助手'), findsOneWidget);
      expect(api.prompts, hasLength(2));
      await tester.pumpWidget(const SizedBox.shrink());
      // Let the completed reply's avatar feedback expire.
      await tester.pump(const Duration(seconds: 3));
    },
  );
}

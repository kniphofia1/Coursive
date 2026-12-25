import 'dart:io';
import 'dart:ui' as ui;

import 'package:coursive/features/study_canvas/study_theme.dart';
import 'package:coursive/theme/glass.dart';
import 'package:coursive/theme/prefs.dart';
import 'package:coursive/theme/theme.dart';
import 'package:coursive/widgets/coursive_markdown.dart';
import 'package:coursive/widgets/ui_fabric/fabric_context.dart';
import 'package:coursive/widgets/ui_fabric/fabric_parser.dart';
import 'package:coursive/widgets/ui_fabric/fabric_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Separate assistant turns keep the real per-message block budget in force.
const _lessons = [
  r'''> [!theorem] 正弦函数的周期
> 将角度增加 $2\pi$，函数值保持不变。

> [!proof]- 从单位圆出发
> 一周后回到原点。

> [!tip] 观察振幅
> 拖动系数，比较波峰高度。

> [!pitfall] 易混概念
> 振幅变化不会改变周期。

> [!warning] 注意单位
> 横坐标以弧度为单位。

> [!example] 一个特例
> 当 $x=0$ 时，两条曲线都通过原点。

<details><summary>查看代入过程</summary>令 x 为零</details>
- [x] 标出第一个波峰

| 角度 | 正弦 | 余弦 |
| --- | --- | --- |
| 0° | 0 | 1 |
| 90° | 1 | 0 |
| 180° | 0 | −1 |''',
  r'''~~~ui:steps title="从圆到曲线"
1. 标记角度 | 确定圆周上的动点
2. 读取纵坐标 | 写下正弦值
3. 连接样本 | 得到平滑的波形
~~~
~~~ui:formula title="观察平方关系"
tex: A^2
expr: A^2
param A: 2 (1..4, 0.5) 振幅
~~~
~~~ui:plot title="比较波形"
expr: A*sin(x)
expr: cos(x)
x: -6..6
param A: 1 (0..2, 0.1) 振幅
mark: ( 0, 1 )
~~~
~~~ui:flow title="建模过程"
dir: LR
A[单位圆] -> B[纵坐标]: 投影
B -> C[波形]: 连线
~~~''',
  r'''~~~ui:compare title="辨析参数"
cols: 参数 | 含义 | 影响
振幅 | 波峰高度 | 纵向伸缩
周期 | 重复间隔 | 横向伸缩
verdict: 两个参数可以独立改变。
~~~
~~~ui:cards title="概念回顾"
一个周期对应多少弧度？ | 两倍圆周率
原点的正弦值 | 零
~~~
~~~ui:check title="随堂练习"
q: 哪一个角的正弦值为零？
a: *0° | 90°
why: 原点处的纵坐标为零。
q: 一个周期内有几个波峰？
answer: 1
~~~
~~~ui:actions
- ask: 再来一题
- open_source: [[e:e1]]
- seek: 02:18
~~~''',
  r'''~~~ui:ref title="延伸练习"
kind: quiz id: missing
~~~
~~~ui:unknown title="旧版交互示例"
保留原始内容，供离线阅读。
~~~''',
];

Future<void> _font(String family, String path) async {
  final bytes = File(path).readAsBytesSync();
  final loader = FontLoader(family)
    ..addFont(Future.value(ByteData.sublistView(bytes)));
  await loader.load();
}

void main() {
  final out = Platform.environment['COURSIVE_FABRIC_SHOTS'];
  const family = 'HarmonyOS Sans SC';
  for (final mode in Brightness.values) {
    for (final surface in [
      UiFabricSurface.sidebar,
      UiFabricSurface.assistant,
      UiFabricSurface.canvas,
      UiFabricSurface.reader,
    ]) {
      testWidgets('Fabric on ${surface.name} with ${mode.name} app theme', (
        t,
      ) async {
        final chat =
            surface == UiFabricSurface.sidebar ||
            surface == UiFabricSurface.assistant;
        final reader = surface == UiFabricSurface.reader;
        final width = reader
            ? 800.0
            : chat
            ? 380.0
            : 400.0;
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = Size(width, 6000);
        addTearDown(t.view.reset);
        SharedPreferences.setMockInitialValues({});
        final prefs = await UiPrefs.load();
        addTearDown(prefs.dispose);
        if (out != null) {
          await t.runAsync(() async {
            await _font(family, Platform.environment['COURSIVE_TEST_FONT']!);
            await _font(
              'MaterialIcons',
              '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
            );
          });
          prefs.fontFamily = family;
        }
        final colors = buildScheme(prefs, mode);
        final key = GlobalKey();
        final store = UiFabricSessionStore();
        final lesson = fabricBlocks(_lessons[2]).toList();
        store.write('2', lesson[0].hash, 'row', '0');
        store.write('2', lesson[2].hash, 'pick0', '0');
        final body = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (i, md) in _lessons.indexed)
              CoursiveMarkdown(
                md,
                fabric: UiFabricContext(
                  surface,
                  scopeId: '$i',
                  store: store,
                  onPinBlock: chat ? (b, v) {} : null,
                  onAskFollowup: (_) {},
                  onSeek: (_) {},
                  onFollowEvidence: (_) {},
                ),
              ),
          ],
        );
        await t.pumpWidget(
          MaterialApp(
            theme: buildTheme(colors, prefs),
            home: Scaffold(
              body: Builder(
                builder: (context) {
                  final paper = StudyChrome.of(context).paper;
                  return Align(
                    alignment: Alignment.topCenter,
                    child: RepaintBoundary(
                      key: key,
                      child: Material(
                        color: reader
                            ? colors.surface
                            : chat
                            ? colors.primaryContainer
                            : paper,
                        child: chat
                            ? GlassSurface(
                                depth: GlassDepth.panel,
                                padding: const EdgeInsets.all(12),
                                child: body,
                              )
                            : Padding(
                                padding: const EdgeInsets.all(16),
                                child: body,
                              ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(find.text('= 4'), findsOneWidget);
        expect(find.text('旧版交互示例'), findsOneWidget);
        expect(find.text('[[e:e1]]'), findsNothing);
        // A bare source action names what it opens, not the evidence ID.
        expect(find.text('e1'), findsNothing);
        expect(find.text('查看来源'), chat ? findsOneWidget : findsNothing);
        expect(find.byTooltip('钉到画布'), chat ? findsNWidgets(7) : findsNothing);
        expect(find.byTooltip('提交答案'), findsOneWidget);
        expect(find.text('0/100'), findsNothing);
        final surfaceBox = t.renderObject<RenderRepaintBoundary>(
          find.byKey(key),
        );
        expect(surfaceBox.size.width, width);
        if (out != null) {
          await t.runAsync(() async {
            final image = await surfaceBox.toImage();
            try {
              final bytes = (await image.toByteData(
                format: ui.ImageByteFormat.png,
              ))!;
              await File('$out/${surface.name}-${mode.name}.png')
                  .writeAsBytes(bytes.buffer.asUint8List());
            } finally {
              image.dispose();
            }
          });
        }
      });
    }
  }
}

import 'dart:ui' show PointerDeviceKind;

import 'package:coursive/widgets/ui_fabric/components/plot.dart';
import 'package:coursive/widgets/ui_fabric/fabric_context.dart';
import 'package:coursive/widgets/ui_fabric/fabric_gate.dart';
import 'package:coursive/widgets/ui_fabric/fabric_parser.dart';
import 'package:coursive/widgets/ui_fabric/fabric_registry.dart';
import 'package:coursive/widgets/ui_fabric/fabric_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'cancel, concurrent pens and focus changes cannot activate a covered control',
    (t) async {
      final focus = FocusNode();
      addTearDown(focus.dispose);
      var activations = 0;
      final store = UiFabricSessionStore();
      Widget build(bool enabled) => MaterialApp(
        home: Scaffold(
          body: Center(
            child: FabricGate(
              host: UiFabricContext(
                UiFabricSurface.canvas,
                scopeId: 'c',
                store: store,
                interactive: enabled,
              ),
              child: TextButton(
                focusNode: focus,
                onPressed: () => activations++,
                child: const Text('Apply'),
              ),
            ),
          ),
        ),
      );
      await t.pumpWidget(build(true));
      final point = t.getCenter(find.text('Apply'));
      final pen = await t.startGesture(point, kind: PointerDeviceKind.stylus);
      await t.pump();
      final eraser = await t.startGesture(
        point,
        kind: PointerDeviceKind.invertedStylus,
      );
      await pen.cancel();
      await t.pump();
      await t.tapAt(point);
      expect(activations, 0);
      await eraser.up();
      await t.pumpAndSettle();
      await t.tapAt(point);
      expect(activations, 1);
      focus.requestFocus();
      await t.pump();
      expect(focus.hasFocus, isTrue);
      await t.pumpWidget(build(false));
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(activations, 1);
      expect(focus.hasFocus, isFalse);
      await t.pumpWidget(build(true));
      await t.tapAt(point);
      expect(activations, 2);
    },
  );
  testWidgets(
    'zoom jitter, pinch cancellation and focus loss preserve plot state',
    (t) async {
      final scale = ValueNotifier<double>(.45);
      addTearDown(scale.dispose);
      final store = UiFabricSessionStore();
      final block = fabricBlocks('~~~ui:plot\nexpr: sin(x)\n~~~').single;
      final host = UiFabricContext(
        UiFabricSurface.canvas,
        scopeId: 'c',
        store: store,
        viewport: scale,
        scale: () => scale.value,
      );
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: FabricRegistry(
                host,
                block,
                (s, {style, selectable = true}) => Text(s),
              ),
            ),
          ),
        ),
      );
      final plot = find.byType(FabricPlot);
      expect(plot, findsOneWidget);
      final point = t.getCenter(plot);
      final first = await t.startGesture(point);
      final second = await t.startGesture(point + const Offset(10, 0));
      await second.moveBy(const Offset(20, 0));
      for (var i = 0; i < 40; i++) {
        scale.value = i.isEven ? .44999 : .45;
        await t.pump();
        expect(plot, i.isEven ? findsNothing : findsOneWidget);
        if (i == 0) {
          await first.cancel();
          await second.cancel();
        }
      }
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(t.binding.transientCallbackCount, 0);
    },
  );
}

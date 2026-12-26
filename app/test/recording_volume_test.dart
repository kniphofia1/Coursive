import 'dart:ui' show PointerDeviceKind;

import 'package:coursive/features/player/lecture_player.dart';
import 'package:coursive/features/player/recording_controls.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Player implements LecturePlayer {
  @override
  double volume = 65;
  @override
  void setVolume(double v) => volume = v;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('a collapsed recording volume control owns no slider overlay', (
    tester,
  ) async {
    final player = _Player();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.centerLeft,
            child: VolumeControl(ctl: player),
          ),
        ),
      ),
    );
    final slider = find.byType(Slider);
    final mute = find.byType(IconButton);
    expect(slider, findsNothing);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(mute));
    await tester.pump();
    expect(slider, findsNothing);
    await tester.pumpAndSettle();
    expect(slider, findsOneWidget);
    expect(tester.getSize(slider).width, greaterThan(0));
    await mouse.moveTo(tester.getCenter(slider));
    await tester.pumpAndSettle();
    expect(slider, findsOneWidget);
    await tester.tapAt(tester.getCenter(slider));
    await tester.pumpAndSettle();
    expect(player.volume, closeTo(50, 1));
    await mouse.moveTo(Offset.zero);
    await tester.pumpAndSettle();
    expect(slider, findsNothing);
    await tester.tap(mute);
    expect(player.volume, 0);
  });
}

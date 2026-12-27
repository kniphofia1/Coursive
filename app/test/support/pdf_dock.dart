import 'dart:convert';

import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_shape_tail.dart';
import 'package:coursive/features/player/dock_document.dart' show DockPageErase;

import 'dart:io';
import 'dart:typed_data';

import 'package:coursive/features/player/pdf_dock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class TestPDF extends Fake implements DockPDF {
  @override
  final bool canExpand = true;
  @override
  final Directory cache = Directory.systemTemp.createTempSync("coursive-test-reader-");
  @override
  Future<void> close() => cache.delete(recursive: true);
  @override
  final String source = 'slides.pdf', output = 'slides · 批注版.pdf';
  @override
  String revision = '';
  @override
  final sizes = List.generate(4, (_) => const Size(600, 500));
  @override
  final int baseMargin = 0;
  @override
  int margin = 0, savedMargin = 0, savedCount = 0;
  @override
  final strokes = <StudyStroke>[];
  @override
  Listenable? get canvasChanges => null;
  @override
  void bindCanvas(StudyDocument doc, String paper) {}
  @override
  bool canEraseStroke(StudyStroke stroke) => true;
  @override
  List<StudyStroke> visiblePage(int page) => strokes.where((s) => s.page == page).toList();
  @override
  ShapeTail? record(List<StudyStroke> gesture, {StudyStroke? freehand}) {
    strokes.addAll(gesture);
    return freehand == null ? null : ShapeTail(strokes, strokes.length - 1);
  }
  @override
  void replace(DockPageErase cut) => cut.commit(strokes);
  @override
  bool get dirty => savedCount != strokes.length;
  @override
  Future<void> save() async {
    saves++;
    savedCount = strokes.length;
    revision = 'updated';
  }

  int saves = 0;
  final rendered = <int>[];
  @override
  Future<Uint8List> render(int page) async {
    rendered.add(page);
    return base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAADklEQVR4nGP4DwYMEAoAU7oL9ZisIGcAAAAASUVORK5CYII=',
    );
  }
}

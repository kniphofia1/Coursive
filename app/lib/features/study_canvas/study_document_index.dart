import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import 'spatial_list.dart';
import 'study_card.dart';
import 'study_content.dart';
import 'study_geometry.dart' show rotatedFrameBounds;
import 'study_ink.dart';

class IndexedStrokes extends SpatialList<StudyStroke> {
  IndexedStrokes(Iterable<StudyStroke> values)
    : super((s) => s.id, (s) => s.points.isEmpty || s.space!=InkSpace.world ? null : s.bounds, cellSize: 128) {
    addAll(values);
  }
  final anchors = <String, Set<String>>{};
  // The main index already covers strokes whose ID is their gesture ID.
  // Keep only additional members, including chunks and eraser fragments.
  final _fragments = <String, Set<String>>{};
  final pictures = StrokePictures();
  void Function(StudyStroke)? retired;
  int pointCount = 0;
  int _paperStrokes = 0;
  bool get hasPaperInk => _paperStrokes != 0;
  Iterable<StudyStroke> anchored(String id) => ordered(anchors[id] ?? const []);
  Iterable<StudyStroke> gestures(Set<String> ids) => ordered([
    for (final id in ids) ...[if (byId(id)?.gesture == id) id, ...?_fragments[id]],
  ]);

  @override
  void attached(StudyStroke value) {
    value.attachCache(pictures);
    pointCount += value.points.length;
    if (value.space != InkSpace.world) _paperStrokes++;
    (anchors[value.anchor] ??= {}).add(value.id);
    if (value.gesture != value.id) {
      (_fragments[value.gesture] ??= {}).add(value.id);
    }
  }

  @override
  void detached(StudyStroke value) {
    value.detachCache(pictures);
    retired?.call(value);
    pointCount -= value.points.length;
    if (value.space != InkSpace.world) _paperStrokes--;
    anchors[value.anchor]?.remove(value.id);
    if (anchors[value.anchor]?.isEmpty == true) anchors.remove(value.anchor);
    if (value.gesture == value.id) return;
    final parts = _fragments[value.gesture];
    parts?.remove(value.id);
    if (parts?.isEmpty == true) _fragments.remove(value.gesture);
  }
}

class CardIndex extends SpatialList<StudyCard> {
  CardIndex() : super((c) => c.id, (c) => rotatedFrameBounds(c.rect, c.rotation));
  final derived = <String>{};
  final sections = <String>{};
  final _hidden = <String>{};

  // Membership is an explicit, single-level relation. Geometry follows the
  // visible bounds even after a member is resized or a proposal is accepted.
  void syncSections() {
    if (sections.isEmpty && _hidden.isEmpty) return;
    for (final id in _hidden) { byId(id)?.hiddenBySection=false; }
    _hidden.clear();
    if (sections.isEmpty) return;
    final bounds=<String,Rect>{};
    for (final c in this) {
      if (c.sectionId.isEmpty || c.isSection || !sections.contains(c.sectionId)) continue;
      if (byId(c.sectionId)!.collapsed) {
        c.hiddenBySection=true;
        _hidden.add(c.id);
      }
      final r=c.visualBounds;
      bounds[c.sectionId]=bounds[c.sectionId]?.expandToInclude(r)??r;
    }
    for (final id in sections) {
      final frame=byId(id)!;
      final r=bounds[id];
      if(r==null) continue;
      final box=Rect.fromLTRB(r.left-28,r.top-68,r.right+28,r.bottom+28);
      if(box.width>100000||box.height>100000)continue;
      frame.rect=frame.collapsed?box.topLeft&const Size(280,48):box;
    }
  }

  void _track(StudyCard value) {
    if (value.derivedAsideCard) {
      derived.add(value.id);
    } else {
      derived.remove(value.id);
    }
  }

  void moved(StudyCard card) {
    _track(card);
    refresh(card.id);
  }

  @override
  void attached(StudyCard value) {
    if(value.isSection)sections.add(value.id);
    _track(value);
    value.observeGeometry(moved);
  }

  @override
  void detached(StudyCard value) {
    derived.remove(value.id);
    sections.remove(value.id);
    value.stopObservingGeometry(moved);
  }

  void release() {
    for (final c in this) {
      detached(c);
    }
    boundsChanged = null;
  }
}

class ConnectionIndex extends SpatialList<StudyConnection> {
  ConnectionIndex(Rect? Function(String) resolve)
    : super((e) => e.id, (e) {
        final a = resolve(e.from), b = resolve(e.to);
        return a == null || b == null ? null : a.expandToInclude(b);
      }, cellSize: 1024);
  final adjacent = <String, Set<String>>{};
  @override
  void attached(StudyConnection value) {
    for (final id in [value.from, value.to]) {
      (adjacent[id] ??= {}).add(value.id);
    }
  }

  @override
  void detached(StudyConnection value) {
    for (final id in [value.from, value.to]) {
      adjacent[id]?.remove(value.id);
      if (adjacent[id]?.isEmpty == true) adjacent.remove(id);
    }
  }

  void ownerMoved(String id, Set<String>? strokes) {
    moved(id);
    if (strokes == null || isEmpty) return;
    for (final stroke in strokes) {
      moved(stroke);
    }
  }

  void moved(String id) {
    for (final edge in adjacent[id] ?? const <String>{}) {
      refresh(edge);
    }
  }
}

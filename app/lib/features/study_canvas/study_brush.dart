import 'dart:math' as math;

import '../../l10n/l10n.dart';

/// Stored with each new stroke; absent settings preserve version-1 ink replay.
class StudyBrush {
  const StudyBrush({
    this.family = 'fountain',
    this.opacity = 1,
    this.pressure = .65,
    this.smoothing = .2,
    this.squareTip = false,
    this.taperStart = 0,
    this.taperEnd = 0,
    this.velocityPressure = 0,
  });
  final String family;
  final double opacity, pressure, smoothing;
  final bool squareTip;
  final double taperStart, taperEnd, velocityPressure;
  static double _unit(Object? v) =>
      v is num && v.isFinite ? v.toDouble().clamp(0, 1) : 0;
  bool get tapered =>
      (taperStart > 0 || taperEnd > 0) &&
      family != 'highlighter' &&
      family != 'ballpoint';
  StudyBrush section(bool first, bool last) => !tapered || (first && last)
      ? this
      : copyWith(
          taperStart: first ? taperStart : 0,
          taperEnd: last ? taperEnd : 0,
        );
  StudyBrush copyWith({
    String? family,
    double? opacity,
    double? pressure,
    double? smoothing,
    bool? squareTip,
    double? taperStart,
    double? taperEnd,
    double? velocityPressure,
  }) => StudyBrush(
    family: family ?? this.family,
    opacity: opacity ?? this.opacity,
    pressure: pressure ?? this.pressure,
    smoothing: smoothing ?? this.smoothing,
    squareTip: squareTip ?? this.squareTip,
    taperStart: taperStart ?? this.taperStart,
    taperEnd: taperEnd ?? this.taperEnd,
    velocityPressure: velocityPressure ?? this.velocityPressure,
  );
  double radiusScale(double raw) {
    if (family == 'ballpoint' || family == 'highlighter') return 1;
    final shaped = math
        .pow(raw.clamp(0, 1), family == 'brush' ? 1.6 : .85)
        .toDouble();
    return (1 - pressure) + pressure * (.15 + .85 * shaped);
  }

  Map<String, dynamic> json() => {
    'family': family,
    'opacity': opacity,
    'pressure': pressure,
    'smoothing': smoothing,
    'square_tip': squareTip,
    if (taperStart != 0) 'taper_start': _unit(taperStart),
    if (taperEnd != 0) 'taper_end': _unit(taperEnd),
    if (velocityPressure != 0) 'velocity_pressure': _unit(velocityPressure),
  };
  factory StudyBrush.fromJson(Map m) => StudyBrush(
    family:
        const {
          'ballpoint',
          'fountain',
          'pencil',
          'brush',
          'highlighter',
        }.contains(m['family'])
        ? '${m['family']}'
        : 'fountain',
    opacity: ((m['opacity'] as num? ?? 1).toDouble()).clamp(.05, 1),
    pressure: ((m['pressure'] as num? ?? .65).toDouble()).clamp(0, 1),
    smoothing: ((m['smoothing'] as num? ?? .2).toDouble()).clamp(0, 1),
    squareTip: m['square_tip'] == true,
    taperStart: _unit(m['taper_start']),
    taperEnd: _unit(m['taper_end']),
    velocityPressure: _unit(m['velocity_pressure']),
  );
}

class StudyPenPreset {
  StudyPenPreset(
    this.name,
    this.color,
    this.width,
    this.brush, {
    this.shapeAssist = true,
  });
  static const _calligraphy = 'preset.calligraphy';
  static const _practice = 'preset.practice';

  // Store stable identifiers so switching languages also updates saved presets.
  String get displayName => switch (name) {
    _calligraphy => l10n.penCalligraphy,
    _practice => l10n.penPractice,
    // Original names are persisted values, including in older libraries.
    '钢笔' => l10n.canvasFountain,
    '圆珠笔' => l10n.canvasBallpoint,
    '铅笔' => l10n.canvasPencil,
    '软笔' => l10n.canvasBrush,
    '荧光笔' => l10n.canvasHighlighter,
    _ => name,
  };

  String name;
  int color;
  double width;
  StudyBrush brush;
  bool shapeAssist;
  Map<String, dynamic> json() => {
    'name': name,
    'color': color,
    'width': width,
    'brush': brush.json(),
    'shape_assist': shapeAssist,
  };
  factory StudyPenPreset.fromJson(Map m) => StudyPenPreset(
    '${m['name'] ?? '收藏笔'}',
    (m['color'] as num? ?? 0xff25344a).toInt(),
    ((m['width'] as num? ?? 3).toDouble()).clamp(.2, 80),
    StudyBrush.fromJson(m['brush'] as Map? ?? {}),
    shapeAssist: m['shape_assist'] != false,
  );
  static List<StudyPenPreset> calligraphy() => [
    StudyPenPreset(
      _calligraphy,
      0xff232b38,
      5.5,
      const StudyBrush(
        family: 'brush',
        pressure: .77,
        smoothing: .35,
        taperStart: .55,
        taperEnd: .95,
        velocityPressure: .72,
      ),
      shapeAssist: false,
    ),
    StudyPenPreset(
      _practice,
      0xff233954,
      3.6,
      const StudyBrush(
        pressure: .56,
        smoothing: .26,
        taperStart: .32,
        taperEnd: .62,
        velocityPressure: .48,
      ),
      shapeAssist: false,
    ),
  ];
  static List<StudyPenPreset> defaults() => [
    StudyPenPreset('钢笔', 0xff26354a, 3, const StudyBrush()),
    StudyPenPreset(
      '圆珠笔',
      0xff6254d7,
      2,
      const StudyBrush(family: 'ballpoint', pressure: 0),
    ),
    StudyPenPreset(
      '铅笔',
      0xff4d5969,
      4,
      const StudyBrush(family: 'pencil', opacity: .9),
    ),
    StudyPenPreset(
      '软笔',
      0xffd65360,
      7,
      const StudyBrush(family: 'brush', pressure: .9, smoothing: .35),
    ),
    StudyPenPreset(
      '荧光笔',
      0xffffd34f,
      22,
      const StudyBrush(
        family: 'highlighter',
        opacity: .35,
        pressure: 0,
        squareTip: true,
      ),
    ),
    ...calligraphy(),
  ];
}

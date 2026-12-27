import 'dart:math' as math;
import 'dart:ui';

/// Seeded trajectories in a 320 × 240 logical-pixel writing area. Negative
/// cases are individual pen contacts, including short strokes and turns.
List<({String? kind, List<Offset> trace})> shapeTraces({int samples = 100}) {
  final random = math.Random(5409);
  double noise() => 2 * random.nextDouble() - 1;
  const center = Offset(160, 120);
  List<Offset> vary(List<Offset> points) {
    final angle = noise() * .32;
    final scale = .84 + noise() * .12;
    return [
      for (final p in points)
        center +
            Offset.fromDirection(
              (p - center).direction + angle,
              (p - center).distance * scale,
            ) +
            Offset(noise(), noise()) * .85,
    ];
  }

  List<Offset> chain(List<Offset> corners) => [
    for (var i = 1; i < corners.length; i++)
      for (var j = 0; j < 10; j++)
        Offset.lerp(corners[i - 1], corners[i], j / 10)!,
    corners.last,
  ];
  List<Offset> roundedBox() {
    final r = 10 + 6 * noise();
    final w = 95 + 14 * noise();
    final h = 58 + 10 * noise();
    final box = Rect.fromCenter(center: center, width: 2 * w, height: 2 * h);
    final corners = [
      box.topRight,
      box.bottomRight,
      box.bottomLeft,
      box.topLeft,
    ];
    return [
      for (var i = 0; i < corners.length; i++)
        for (var j = 0; j <= 10; j++)
          corners[i] + Offset.fromDirection((i - 1 + j / 10) * math.pi / 2, r),
      corners.first + Offset(0, -r),
    ];
  }

  List<Offset> circle() {
    final turns = 1.12 + .075 * noise(), radius = 85 + 12 * noise();
    return [
      for (var i = 0; i <= 112; i++)
        center + Offset.fromDirection(2 * math.pi * i * turns / 112, radius),
    ];
  }

  List<Offset> arrow(bool curved) {
    final bend = curved ? 110 + 15 * noise() : 0.0;
    const tip = Offset(270, 120);
    final tang = Offset(220, bend * 2).direction;
    final wing = 28 + noise() * 8;
    return [
      for (var i = 0; i < 65; i++)
        Offset(50 + 220 * i / 65, 120 - 2 * bend * (i / 65) * (1 - i / 65)),
      ...chain([
        tip,
        tip - Offset.fromDirection(tang - .6, wing),
        tip + Offset(noise(), noise()) * 2,
        tip - Offset.fromDirection(tang + .6, wing),
      ]),
    ];
  }

  const writing = [
    [Offset(150, 105), Offset(165, 104), Offset(174, 106)],
    [Offset(160, 100), Offset(159, 115), Offset(160, 125)],
    [Offset(146, 100), Offset(150, 102), Offset(159, 112)],
    [Offset(145, 100), Offset(178, 97), Offset(172, 135)],
    [Offset(164, 91), Offset(160, 143), Offset(149, 137)],
    [Offset(131, 101), Offset(180, 96), Offset(154, 127), Offset(184, 149)],
    [Offset(140, 92), Offset(137, 146), Offset(182, 142), Offset(184, 132)],
    [Offset(154, 93), Offset(148, 113), Offset(173, 110), Offset(148, 147)],
    [
      Offset(158, 92),
      Offset(148, 124),
      Offset(178, 119),
      Offset(173, 145),
      Offset(161, 139),
    ],
    [Offset(136, 107), Offset(179, 105), Offset(142, 132), Offset(180, 129)],
  ];
  return [
    for (var i = 0; i < samples; i++)
      switch (i % 4) {
        0 => (kind: 'rectangle', trace: vary(roundedBox())),
        1 => (kind: 'circle', trace: vary(circle())),
        2 => (kind: 'arrow', trace: vary(arrow(false))),
        _ => (kind: 'curvedArrow', trace: vary(arrow(true))),
      },
    for (var i = 0; i < samples; i++)
      (kind: null, trace: vary(chain(writing[i % writing.length]))),
  ];
}

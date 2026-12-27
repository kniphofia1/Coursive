import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../theme/tokens.dart';

/// Shared by the canvas controls and the application overlays above a route.
abstract final class CanvasToolbarLayout {
  static bool get touch =>
      defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS;
  static double get height => touch ? 44 : Space.xxl;
  static double get hitSize => touch ? 44 : Space.xxl;
  static double get top => Platform.isMacOS ? 28 : Space.sm;
  static bool stacked(double width) => width < 900;
  static double bottom(double width) => top + (stacked(width) ? 2 * height + Space.sm : height);
}

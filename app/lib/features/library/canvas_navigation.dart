import 'package:flutter/material.dart';

import '../player/player_page.dart';
import 'notebooks.dart';

/// Opens a canvas listed by /api/canvases.
Future<void> openCanvasSummary(
  BuildContext context,
  Map canvas, {
  String? initialCardId,
}) async {
  final id = canvas['id'] as String;
  final request = canvas['desk_request_id'];
  final settings = request is String
      ? RouteSettings(name: '/desk-action/$request')
      : null;
  if (canvas['lectureId'] case final String lectureId when lectureId.isNotEmpty) {
    await Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute(
        settings: settings,
        builder: (_) => PlayerPage(
          lectureId: lectureId,
          startInCanvas: true,
          canvasCardId: initialCardId,
        ),
      ),
    );
    return;
  }
  await openNotebook(
    context,
    id,
    canvas['title'] as String? ?? '',
    initialCardId: initialCardId,
    routeSettings: settings,
  );
}

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/profile.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import 'canvas_start.dart';
import 'home_layout.dart';
import 'home_activity.dart';
import 'home_continue.dart';
import 'home_courses.dart';
import 'home_greeting.dart';
import 'home_schedule.dart';
import 'home_shortcuts.dart';
import 'home_tile_frame.dart';
export 'home_shortcuts.dart' show pickCanvasFiles;
export 'home_tile_frame.dart' show HomeTileFrame;
export 'home_greeting.dart' show GreetingTile;

/// The body of a home tile for [tile], at the size it is drawn, filling
/// the cell it was given. Each module has a layout per [TileForm]: one
/// figure on a small square, a row of items on a strip, the full module
/// under a header on larger tiles.
Widget buildHomeModule(
  BuildContext context,
  HomeTile tile, {
  VoidCallback? onCustomize,
}) {
  final form = tile.size.form;
  return switch (tile.module) {
    HomeModule.greeting => GreetingTile(form: form, onCustomize: onCustomize),
    HomeModule.quote => Selector<UserProfile, String>(
      selector: (_, profile) => profile.quoteTypes.join(),
      builder: (_, categories, _) => HomeQuoteTile(
        key: ValueKey(categories),
        form: form,
        categories: categories,
      ),
    ),
    HomeModule.canvases => HomeTileFrame(
      module: tile.module,
      dense: form.strip,
      padding: form.strip
          ? const EdgeInsets.fromLTRB(Space.md, Space.sm, 0, Space.md)
          : const EdgeInsets.fromLTRB(Space.lg, Space.md, 0, Space.md),
      action: IconButton(
        tooltip: l10n.homeImportFiles,
        visualDensity: form.strip ? VisualDensity.compact : null,
        icon: const Icon(Icons.upload_file_rounded),
        onPressed: () => pickCanvasFiles(context),
      ),
      child: CanvasGrid(dense: form.strip),
    ),
    HomeModule.continueWatching => HomeContinueTile(form: form),
    HomeModule.upNext => HomeUpNextTile(form: form),
    HomeModule.downloads => HomeDownloadsTile(form: form),
    HomeModule.quickActions => HomeQuickTile(form: form),
    HomeModule.activity => HomeActivityTile(form: form),
    HomeModule.courses => HomeCoursesTile(form: form),
  };
}

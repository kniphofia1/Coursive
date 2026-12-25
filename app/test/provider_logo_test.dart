import 'dart:io';

import 'package:coursive/features/settings/provider_presets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';

String? _svgAsset(WidgetTester t) {
  final loader = t.widget<SvgPicture>(find.byType(SvgPicture)).bytesLoader;
  return loader is SvgAssetLoader ? loader.assetName : null;
}

Future<void> _pumpLogo(WidgetTester t, String id, Brightness brightness) async {
  await t.pumpWidget(
    MaterialApp(
      theme: ThemeData(brightness: brightness),
      home: ProviderLogo(providerId: id),
    ),
  );
  // MaterialApp animates a theme change; read the logo once it lands.
  await t.pumpAndSettle();
}

void main() {
  test('every preset logo is a bundled asset', () {
    for (final p in kProviderPresets) {
      expect(
        File('assets/providers/${p.logo}').existsSync(),
        isTrue,
        reason: p.providerId,
      );
    }
  });

  testWidgets('agent channels draw the agent mark, not the vendor logo', (
    t,
  ) async {
    await _pumpLogo(t, 'openai-codex', Brightness.dark);
    expect(_svgAsset(t), 'assets/providers/codex-color.svg');
    await _pumpLogo(t, 'antigravity-cli', Brightness.dark);
    final image = t.widget<Image>(find.byType(Image)).image;
    expect(
      image is AssetImage ? image.assetName : null,
      'assets/providers/antigravity-color.png',
    );
  });

  testWidgets('a white mark switches to its dark variant on light themes', (
    t,
  ) async {
    await _pumpLogo(t, 'moonshotai-cn', Brightness.light);
    expect(_svgAsset(t), 'assets/providers/kimi-color-light.svg');
    await _pumpLogo(t, 'moonshotai-cn', Brightness.dark);
    expect(_svgAsset(t), 'assets/providers/kimi-color.svg');
  });
}

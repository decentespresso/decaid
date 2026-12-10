import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _referenceSteps = [
  'welcome',
  'import',
  'nearby',
  'bluetooth',
  'bluetoothGuide',
  'location',
  'notifications',
  'battery',
  'account',
  'devices',
  'skin',
  'plugins',
  'learn',
  'ready',
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final step in _referenceSteps) {
    for (final variant in ['portrait', 'wide']) {
      final path = 'assets/onboarding/$step-$variant.webp';
      test('$path is bundled and decodes', () async {
        final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
        expect(manifest.listAssets(), contains(path));

        final data = await rootBundle.load(path);
        final codec = await ui.instantiateImageCodec(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        );
        addTearDown(codec.dispose);
        final frame = await codec.getNextFrame();
        addTearDown(frame.image.dispose);
        expect(frame.image.width, greaterThan(0));
        expect(frame.image.height, greaterThan(0));
      });
    }
  }
}

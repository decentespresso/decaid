import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/debug_feature/firmware_upload_progress.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

void main() {
  group('FirmwareUploadProgress', () {
    test('waits before the first reported fraction', () {
      final progress = FirmwareUploadProgress(elapsed: () => Duration.zero);

      expect(progress.value.phase, FirmwareUploadPhase.waiting);
      expect(progress.value.fraction, 0);
      expect(progress.value.remaining, isNull);
    });

    test('estimates from the transfer, not from when the popup opened', () {
      var elapsed = Duration.zero;
      final progress = FirmwareUploadProgress(elapsed: () => elapsed);

      elapsed = const Duration(minutes: 2);
      progress.report(0.1);
      expect(progress.value.phase, FirmwareUploadPhase.uploading);
      expect(progress.value.fraction, 0.1);
      expect(
        progress.value.remaining,
        isNull,
        reason: 'estimated before any transfer time was measured',
      );

      elapsed = const Duration(minutes: 2, seconds: 10);
      progress.report(0.2);
      expect(progress.value.remaining, const Duration(seconds: 80));
    });

    test('waits for a measurable elapsed time and gain', () {
      var elapsed = const Duration(seconds: 5);
      final progress = FirmwareUploadProgress(elapsed: () => elapsed);

      progress.report(0.1);
      expect(progress.value.remaining, isNull);

      elapsed = const Duration(seconds: 5, milliseconds: 400);
      progress.report(0.105);
      expect(
        progress.value.remaining,
        isNull,
        reason: 'estimated from under a second of transfer',
      );

      elapsed = const Duration(seconds: 7);
      progress.report(0.107);
      expect(
        progress.value.remaining,
        isNull,
        reason: 'estimated from an unmeasurable gain',
      );

      progress.report(0.3);
      expect(progress.value.remaining, const Duration(seconds: 7));
    });

    test('ignores a finite fraction outside the upload range', () {
      var elapsed = Duration.zero;
      final progress = FirmwareUploadProgress(elapsed: () => elapsed);

      progress.report(0.4);
      elapsed = const Duration(seconds: 20);
      progress.report(1.5);

      expect(progress.value.phase, FirmwareUploadPhase.uploading);
      expect(
        progress.value.fraction,
        0.4,
        reason: 'a fraction above the upload range completed the upload',
      );

      progress.report(40);
      expect(progress.value.phase, FirmwareUploadPhase.uploading);
      expect(progress.value.fraction, 0.4);
      expect(progress.value.remaining, isNull);
    });

    test('ignores duplicate and backwards fractions', () {
      var elapsed = Duration.zero;
      final progress = FirmwareUploadProgress(elapsed: () => elapsed);

      progress.report(0.5);
      final first = progress.value;

      elapsed = const Duration(minutes: 1);
      progress.report(0.5);
      expect(progress.value.phase, first.phase);
      expect(progress.value.fraction, first.fraction);
      expect(progress.value.remaining, first.remaining);

      progress.report(0.3);
      expect(progress.value.fraction, 0.5);
      expect(progress.value.remaining, first.remaining);
    });

    test('ignores an invalid fraction', () {
      final progress = FirmwareUploadProgress(
        elapsed: () => const Duration(seconds: 10),
      );

      progress.report(double.nan);
      progress.report(double.infinity);
      progress.report(double.negativeInfinity);
      progress.report(-0.5);

      expect(progress.value.phase, FirmwareUploadPhase.waiting);
      expect(progress.value.fraction, 0);
      expect(progress.value.remaining, isNull);
    });

    test('reports verification at a completed upload', () {
      final progress = FirmwareUploadProgress(
        elapsed: () => const Duration(seconds: 10),
      );

      progress.report(1);

      expect(progress.value.phase, FirmwareUploadPhase.verifying);
      expect(progress.value.fraction, 1);
      expect(progress.value.remaining, isNull);
    });

    test('does not move backwards after a completed upload', () {
      final progress = FirmwareUploadProgress(
        elapsed: () => const Duration(seconds: 10),
      );

      progress.report(1);
      progress.report(0.6);

      expect(progress.value.phase, FirmwareUploadPhase.verifying);
      expect(progress.value.fraction, 1);
    });
  });

  group('FirmwareUploadProgressView', () {
    testWidgets(
      'renders waiting, estimating, a real estimate and verification',
      (tester) async {
        var elapsed = Duration.zero;
        final progress = FirmwareUploadProgress(elapsed: () => elapsed);
        await _pumpProgress(tester, progress);

        expect(_bar(tester).value, 0);
        expect(_percent(tester), '0%');
        expect(_estimate(tester), 'Waiting for the upload to start…');

        elapsed = const Duration(minutes: 2);
        progress.report(0.5);
        await tester.pump();

        expect(_bar(tester).value, 0.5);
        expect(_percent(tester), '50%');
        expect(_estimate(tester), 'Estimating…');

        elapsed = const Duration(minutes: 2, seconds: 40);
        progress.report(0.75);
        await tester.pump();

        expect(_percent(tester), '75%');
        expect(_estimate(tester), '40s remaining');

        elapsed = const Duration(minutes: 3, seconds: 20);
        progress.report(0.995);
        await tester.pump();

        expect(
          _percent(tester),
          '99%',
          reason: 'rounded a partial upload up to a completed one',
        );
        expect(_estimate(tester), endsWith('remaining'));

        progress.report(1);
        await tester.pump();

        expect(_bar(tester).value, 1);
        expect(_percent(tester), '100%');
        expect(
          _estimate(tester),
          'Upload sent. Waiting for the machine to verify it.',
        );
        expect(find.textContaining('Staged'), findsNothing);
        expect(find.textContaining('Complete'), findsNothing);
      },
    );

    testWidgets('keeps the same presentation in a narrow dialog', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var elapsed = const Duration(seconds: 100);
      final progress = FirmwareUploadProgress(elapsed: () => elapsed);
      await _pumpProgress(tester, progress);

      progress.report(0.2);
      elapsed = const Duration(seconds: 120);
      progress.report(0.3);
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(_percent(tester), '30%');
      expect(_estimate(tester), '2m 20s remaining');
    });
  });
}

Future<void> _pumpProgress(
  WidgetTester tester,
  FirmwareUploadProgress progress,
) async {
  await tester.pumpWidget(
    ShadApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 320,
            child: FirmwareUploadProgressView(progress: progress),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

ShadProgress _bar(WidgetTester tester) =>
    tester.widget<ShadProgress>(find.byKey(firmwareUploadProgressKey));

String _percent(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(firmwareUploadPercentKey)).data!;

String _estimate(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(firmwareUploadEstimateKey)).data!;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/scale_controller.dart';
import 'package:reaprime/src/debug_feature/scale_debug_view.dart';
import 'package:reaprime/src/models/device/scale.dart';
import 'package:reaprime/src/services/device_operation_admission.dart';
import 'package:shadcn_ui/shadcn_ui.dart' hide Scale;

import '../helpers/test_scale.dart';

class _BlockedDebugScale extends TestScale {
  final connectCompleter = Completer<void>();
  final tareCompleter = Completer<void>();
  bool blockConnect = false;
  bool failConnect = false;

  @override
  Future<void> onConnect() {
    if (blockConnect) {
      return connectCompleter.future.then((_) {
        if (failConnect) throw StateError('connect failed');
      });
    }
    return super.onConnect();
  }

  @override
  Future<void> tare() {
    tareCallCount++;
    return tareCompleter.future;
  }
}

class _BlockedDebugCommandsScale extends TestScale {
  Completer<void> backend = Completer<void>();
  int commandCalls = 0;

  Future<void> _command() {
    commandCalls++;
    return backend.future;
  }

  @override
  Future<void> tare() => _command();

  @override
  Future<void> wakeDisplay() => _command();

  @override
  Future<void> sleepDisplay() => _command();

  @override
  Future<void> startTimer() => _command();

  @override
  Future<void> stopTimer() => _command();

  @override
  Future<void> resetTimer() => _command();
}

void main() {
  testWidgets(
    'raw debug tare retains the shared lease until backend settlement',
    (tester) async {
      final admission = DeviceOperationAdmission();
      final scale = _BlockedDebugScale();
      final controller = ScaleController(admission: admission);
      addTearDown(() {
        controller.dispose();
        scale.dispose();
      });
      scale.emitSnapshot(
        ScaleSnapshot(timestamp: DateTime(2026), weight: 0, batteryLevel: 100),
      );

      await tester.pumpWidget(
        ShadApp(
          home: ScaleDebugView(scale: scale, scaleController: controller),
        ),
      );
      await tester.pump();
      expect(find.text('Tare'), findsOneWidget);

      await tester.tap(find.text('Tare'));
      await tester.pump();
      expect(scale.tareCallCount, 1);
      expect(admission.activeOperationCount, 1);
      expect(admission.unresolvedBackendCount, 1);
      expect(admission.tryAcquireRestoration().isRefused, isTrue);

      scale.tareCompleter.complete();
      await tester.pump();
      expect(admission.activeOperationCount, 0);
      expect(admission.unresolvedBackendCount, 0);
    },
  );

  testWidgets('raw debug command is refused while restoration is held', (
    tester,
  ) async {
    final admission = DeviceOperationAdmission();
    final scale = _BlockedDebugScale();
    final controller = ScaleController(admission: admission);
    addTearDown(() {
      controller.dispose();
      scale.dispose();
    });
    scale.emitSnapshot(
      ScaleSnapshot(timestamp: DateTime(2026), weight: 0, batteryLevel: 100),
    );
    await tester.pumpWidget(
      ShadApp(
        home: ScaleDebugView(scale: scale, scaleController: controller),
      ),
    );
    await tester.pump();
    final restoration = admission.tryAcquireRestoration().value!;

    await tester.tap(find.text('Tare'));
    await tester.pump();
    expect(scale.tareCallCount, 0);
    expect(admission.activeOperationCount, 0);
    admission.release(restoration);
  });

  testWidgets('raw debug timer and display commands retain admission', (
    tester,
  ) async {
    final admission = DeviceOperationAdmission();
    final scale = _BlockedDebugCommandsScale();
    final controller = ScaleController(admission: admission);
    addTearDown(() {
      controller.dispose();
      scale.dispose();
    });
    scale.emitSnapshot(
      ScaleSnapshot(timestamp: DateTime(2026), weight: 0, batteryLevel: 100),
    );
    await tester.pumpWidget(
      ShadApp(
        home: ScaleDebugView(scale: scale, scaleController: controller),
      ),
    );
    await tester.pump();

    for (final label in ['Tare', 'Wake', 'Sleep', 'Start', 'Stop', 'Reset']) {
      await tester.tap(find.text(label));
      await tester.pump();
      expect(scale.commandCalls, greaterThan(0), reason: label);
      expect(admission.activeOperationCount, 1, reason: label);
      expect(admission.unresolvedBackendCount, 1, reason: label);
      expect(admission.tryAcquireRestoration().isRefused, isTrue);
      scale.backend.complete();
      await tester.pump();
      scale.backend = Completer<void>();
      expect(admission.activeOperationCount, 0, reason: label);
      expect(admission.unresolvedBackendCount, 0, reason: label);
    }
  });

  testWidgets('raw debug connect is governed before and after restoration', (
    tester,
  ) async {
    final admission = DeviceOperationAdmission();
    final scale = _BlockedDebugScale()
      ..blockConnect = true
      ..failConnect = true;
    final controller = ScaleController(admission: admission);
    addTearDown(() {
      controller.dispose();
      scale.dispose();
    });
    await tester.pumpWidget(
      ShadApp(
        home: ScaleDebugView(scale: scale, scaleController: controller),
      ),
    );
    await tester.pump();

    expect(admission.activeOperationCount, 1);
    expect(admission.unresolvedBackendCount, 1);
    expect(admission.tryAcquireRestoration().isRefused, isTrue);
    scale.connectCompleter.complete();
    await tester.pump();
    expect(admission.activeOperationCount, 0);

    final restoration = admission.tryAcquireRestoration().value!;
    scale.blockConnect = true;
    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(admission.activeOperationCount, 0);
    expect(admission.unresolvedBackendCount, 0);
    admission.release(restoration);
  });
}

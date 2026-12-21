import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/auxiliary_scale_registry.dart';
import 'package:reaprime/src/controllers/grinder_controller.dart';
import 'package:reaprime/src/controllers/scale_controller.dart';
import 'package:reaprime/src/models/device/scale.dart';
import 'package:reaprime/src/services/device_operation_admission.dart';

import '../helpers/test_grinder.dart';
import '../helpers/test_scale.dart';

class _ThrowingScale extends TestScale {
  @override
  Future<void> tare() => throw StateError('tare failed synchronously');
}

class _ThrowingGrinder extends TestGrinder {
  _ThrowingGrinder() : super(deviceId: 'throwing-grinder');

  @override
  Future<void> stop() => throw StateError('stop failed synchronously');
}

void main() {
  test('scale sync throw releases its admission lease', () async {
    final admission = DeviceOperationAdmission();
    final scale = _ThrowingScale();
    final controller = ScaleController(admission: admission);
    addTearDown(() {
      controller.dispose();
      scale.dispose();
    });
    await controller.connectToScale(scale);

    await expectLater(controller.tare(), throwsStateError);
    expect(admission.tryAcquireRestoration().isAdmitted, isTrue);
  });

  test('grinder stop is governed and sync throw releases its lease', () async {
    final admission = DeviceOperationAdmission();
    final grinder = _ThrowingGrinder();
    final controller = GrinderController(admission: admission);
    addTearDown(() async {
      await controller.dispose();
      await grinder.dispose();
    });
    await controller.connectToGrinder(grinder);

    await expectLater(controller.stop(), throwsStateError);
    expect(admission.tryAcquireRestoration().isAdmitted, isTrue);
  });

  test('auxiliary tare sync throw releases its admission lease', () async {
    final admission = DeviceOperationAdmission();
    final scale = _ThrowingScale();
    final registry = AuxiliaryScaleRegistry(admission: admission);
    addTearDown(() async {
      await registry.dispose();
      scale.dispose();
    });
    await registry.connect(scale, isPrimaryClaimed: (_) => false);

    await expectLater(registry.tare(scale.deviceId), throwsStateError);
    expect(admission.tryAcquireRestoration().isAdmitted, isTrue);
  });

  test(
    'selected scale commands retain admission until native settlement',
    () async {
      final admission = DeviceOperationAdmission();
      final scale = _BlockedScale();
      final controller = ScaleController(admission: admission);
      addTearDown(() {
        controller.dispose();
        scale.dispose();
      });
      await controller.connectToScale(scale);

      final command = controller.tare();
      await Future<void>.delayed(Duration.zero);
      expect(scale.tareCallCount, 1);
      expect(admission.activeOperationCount, 1);
      expect(admission.unresolvedBackendCount, 1);
      expect(admission.tryAcquireRestoration().isRefused, isTrue);

      scale.tareCompleter.complete();
      await command;
      expect(admission.activeOperationCount, 0);
      expect(admission.unresolvedBackendCount, 0);
      expect(admission.tryAcquireRestoration().isAdmitted, isTrue);
    },
  );

  test(
    'selected scale commands refuse without backend during restoration',
    () async {
      final admission = DeviceOperationAdmission();
      final scale = TestScale();
      final controller = ScaleController(admission: admission);
      addTearDown(() {
        controller.dispose();
        scale.dispose();
      });
      await controller.connectToScale(scale);
      final restoration = admission.tryAcquireRestoration().value!;

      await expectLater(
        controller.tare(),
        throwsA(isA<ScaleOperationException>()),
      );
      expect(scale.tareCallCount, 0);
      admission.release(restoration);
    },
  );
}

class _BlockedScale extends TestScale {
  final tareCompleter = Completer<void>();

  @override
  Future<void> tare() {
    tareCallCount++;
    return tareCompleter.future;
  }
}

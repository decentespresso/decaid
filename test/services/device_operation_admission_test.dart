import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/services/device_operation_admission.dart';

void main() {
  test('restoration admission is synchronous and refuses the race winner', () {
    final admission = DeviceOperationAdmission();
    final operation = admission.tryAcquireHostOperation(
      HostOperationKind.machineWrite,
    );
    expect(operation.isAdmitted, isTrue);

    final restoration = admission.tryAcquireRestoration();
    expect(restoration.isAdmitted, isFalse);
    expect(restoration.code, AdmissionRefusalCode.activeOperation);

    admission.release(operation.value!);
    final acquired = admission.tryAcquireRestoration();
    expect(acquired.isAdmitted, isTrue);
    expect(
      admission.tryAcquireHostOperation(HostOperationKind.scaleCommand).code,
      AdmissionRefusalCode.restorationInProgress,
    );
    admission.release(acquired.value!);
  });

  test('restoration admission cannot be acquired twice', () {
    final admission = DeviceOperationAdmission();
    final first = admission.tryAcquireRestoration();
    expect(first.isAdmitted, isTrue);
    final second = admission.tryAcquireRestoration();
    expect(second.isAdmitted, isFalse);
    expect(second.code, AdmissionRefusalCode.restorationInProgress);

    admission.release(first.value!);
    expect(admission.tryAcquireRestoration().isAdmitted, isTrue);
  });

  test(
    'independent backend completions keep the parent operation active',
    () async {
      final admission = DeviceOperationAdmission();
      final parent = admission
          .tryAcquireHostOperation(HostOperationKind.connection)
          .value!;
      final child = admission
          .tryAcquireHostOperation(HostOperationKind.connection)
          .value!;
      final parentBackend = Completer<void>();
      final childBackend = Completer<void>();
      final parentTracked = admission.trackBackend(
        parent,
        parentBackend.future,
      );
      final childTracked = admission.trackBackend(child, childBackend.future);

      childBackend.complete();
      await childTracked;
      expect(admission.activeOperationCount, 1);
      expect(
        admission.tryAcquireRestoration().code,
        AdmissionRefusalCode.activeOperation,
      );

      parentBackend.complete();
      await parentTracked;
      expect(admission.activeOperationCount, 0);
    },
  );

  test('caller timeout does not release an unresolved backend', () async {
    final admission = DeviceOperationAdmission();
    final operation = admission
        .tryAcquireHostOperation(HostOperationKind.connection)
        .value!;
    final backend = Completer<void>();
    final tracked = admission.trackBackend(operation, backend.future);

    await expectLater(
      tracked.timeout(Duration.zero),
      throwsA(isA<TimeoutException>()),
    );
    expect(
      admission.tryAcquireRestoration().code,
      AdmissionRefusalCode.activeOperation,
    );

    backend.complete();
    await tracked;
    expect(admission.tryAcquireRestoration().isAdmitted, isTrue);
  });

  test('backend errors release the active operation exactly once', () async {
    final admission = DeviceOperationAdmission();
    final operation = admission
        .tryAcquireHostOperation(HostOperationKind.machineWrite)
        .value!;
    final tracked = admission.trackBackend<void>(
      operation,
      Future<void>.error(StateError('backend failed')),
    );
    await expectLater(tracked, throwsStateError);
    expect(admission.tryAcquireRestoration().isAdmitted, isTrue);
  });

  test('leases release idempotently and cleanup is capability based', () {
    final admission = DeviceOperationAdmission();
    final restoration = admission.tryAcquireRestoration().value!;
    final cleanup = admission.cleanup(restoration);
    expect(cleanup.canRun(HostOperationKind.disconnect), isTrue);
    expect(cleanup.canRun(HostOperationKind.machineWrite), isFalse);
    admission.release(restoration);
    admission.release(restoration);
    expect(admission.tryAcquireRestoration().isAdmitted, isTrue);
  });

  test('restoration release waits for an unresolved cleanup backend', () async {
    final admission = DeviceOperationAdmission();
    final restoration = admission.tryAcquireRestoration().value!;
    final cleanup = admission.cleanup(restoration);
    final backend = Completer<void>();
    final tracked = cleanup.trackBackend(
      HostOperationKind.idle,
      backend.future,
    );

    admission.release(restoration);
    expect(admission.isRestoring, isTrue);
    expect(
      admission.tryAcquireHostOperation(HostOperationKind.machineWrite).code,
      AdmissionRefusalCode.restorationInProgress,
    );

    backend.complete();
    await tracked;
    expect(admission.isRestoring, isFalse);
  });

  test('shutdown refuses new work and preserves diagnostics', () async {
    final admission = DeviceOperationAdmission();
    final operation = admission
        .tryAcquireHostOperation(HostOperationKind.grinderCommand)
        .value!;
    final closing = admission.close();
    expect(
      admission.tryAcquireRestoration().code,
      AdmissionRefusalCode.shutdown,
    );
    admission.release(operation);
    await closing;
    expect(admission.isClosed, isTrue);
  });

  test(
    'bounded shutdown reports unresolved backend without clearing counts',
    () {
      fakeAsync((async) {
        final admission = DeviceOperationAdmission(
          closeTimeout: const Duration(seconds: 10),
        );
        final operation = admission
            .tryAcquireHostOperation(HostOperationKind.connection)
            .value!;
        final backend = Completer<void>();
        final tracked = admission.trackBackend(operation, backend.future);
        Object? closeError;
        admission.close().then<void>(
          (_) {},
          onError: (Object error, StackTrace _) => closeError = error,
        );

        async.elapse(const Duration(seconds: 10));
        async.flushMicrotasks();
        expect(closeError, isA<DeviceOperationAdmissionException>());
        expect(admission.isClosing, isTrue);
        expect(admission.isClosed, isFalse);
        expect(admission.activeOperationCount, 1);
        expect(admission.unresolvedBackendCount, 1);
        expect(
          closeError,
          isA<DeviceOperationAdmissionException>().having(
            (error) => error.unresolvedBackendCount,
            'unresolvedBackendCount',
            1,
          ),
        );

        backend.complete();
        async.flushMicrotasks();
        expect(admission.activeOperationCount, 0);
        expect(admission.unresolvedBackendCount, 0);
        expect(admission.isClosed, isTrue);
        tracked.ignore();
      });
    },
  );
}

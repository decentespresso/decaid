import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/services/device_operation_admission.dart';
import 'package:reaprime/src/models/device/machine.dart';

import '../helpers/test_de1.dart';

void main() {
  test('refused machine write never enters the write queue', () {
    final admission = DeviceOperationAdmission();
    final controller = De1Controller(
      controller: DeviceController(const []),
      admission: admission,
    );
    final restoration = admission.tryAcquireRestoration().value!;

    expect(
      () => controller.runDeviceWrite((device) async {}),
      throwsA(
        isA<DeviceOperationAdmissionException>().having(
          (error) => error.code,
          'code',
          AdmissionRefusalCode.restorationInProgress,
        ),
      ),
    );
    expect(controller.pendingDeviceWriteCount, 0);
    admission.release(restoration);
  });

  test('idle safety stop remains admitted during restoration', () async {
    final admission = DeviceOperationAdmission();
    final controller = De1Controller(
      controller: DeviceController(const []),
      admission: admission,
    );
    final machine = TestDe1();
    addTearDown(machine.dispose);
    await controller.connectToDe1(machine);
    final restoration = admission.tryAcquireRestoration().value!;

    await controller.requestMachineState(MachineState.idle);

    expect(admission.activeOperationCount, 0);
    admission.release(restoration);
  });
}

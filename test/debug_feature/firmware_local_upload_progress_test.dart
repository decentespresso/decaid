import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:file_picker/src/platform/file_picker_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/debug_feature/debug_item_details_view.dart';
import 'package:reaprime/src/debug_feature/firmware_upload_progress.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../helpers/test_de1.dart';

final class _FirmwarePicker extends FilePickerPlatform {
  _FirmwarePicker(this.path);

  final String path;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
    bool cancelUploadOnWindowBlur = true,
  }) async => FilePickerResult([
    PlatformFile(name: 'firmware.bin', size: 4, path: path),
  ]);
}

final class _UploadDe1 extends TestDe1 {
  final Completer<void> upload = Completer<void>();
  void Function(double progress) reporter = (_) {};
  bool wired = false;
  int cancels = 0;

  @override
  Future<void> updateFirmware(
    Uint8List fwImage, {
    required void Function(double progress) onProgress,
  }) {
    wired = true;
    reporter = onProgress;
    return upload.future;
  }

  @override
  Future<void> cancelFirmwareUpload() async {
    cancels++;
  }
}

Future<void> _pumpMachine(WidgetTester tester, _UploadDe1 machine) async {
  await tester.binding.setSurfaceSize(const Size(1200, 2000));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    ScaffoldMessenger(
      child: ShadApp(home: De1DebugView(machine: machine, de1Controller: null)),
    ),
  );
  await tester.pumpAndSettle();
}

bool get _localUploadShown =>
    find.byKey(firmwareUploadProgressKey).evaluate().isNotEmpty;

Future<void> _openLocalUpload(WidgetTester tester) async {
  await tester.tap(find.text('Update from file'));
  for (var turn = 0; turn < 500 && !_localUploadShown; turn++) {
    await tester.runAsync(() => pumpEventQueue(times: 1));
    await tester.pump();
  }
  expect(
    find.byKey(firmwareUploadProgressKey),
    findsOneWidget,
    reason: 'the picked file was never read into the local upload dialog',
  );
  await tester.pump(const Duration(milliseconds: 300));
}

String _estimate(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(firmwareUploadEstimateKey)).data!;

void main() {
  testWidgets('the local firmware dialog shares the upload progress widget', (
    tester,
  ) async {
    final directory = Directory.systemTemp.createTempSync('firmware-pick-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final file = File('${directory.path}/firmware.bin')
      ..writeAsBytesSync(const [1, 2, 3, 4]);
    final picker = FilePickerPlatform.instance;
    FilePickerPlatform.instance = _FirmwarePicker(file.path);
    addTearDown(() => FilePickerPlatform.instance = picker);
    final machine = _UploadDe1();
    addTearDown(machine.dispose);
    await _pumpMachine(tester, machine);

    await _openLocalUpload(tester);

    expect(find.text('Updating firmware…'), findsOneWidget);
    expect(find.byKey(firmwareUploadProgressKey), findsOneWidget);
    expect(find.text('0%'), findsOneWidget);
    expect(_estimate(tester), 'Waiting for the upload to start…');
    expect(machine.wired, isTrue, reason: 'the upload reported no progress');
    final report = machine.reporter;

    report(double.nan);
    await tester.pump();
    expect(
      find.text('0%'),
      findsOneWidget,
      reason: 'an invalid fraction changed the progress bar',
    );

    report(0.25);
    await tester.pump();
    expect(find.text('25%'), findsOneWidget);
    expect(
      _estimate(tester),
      'Estimating…',
      reason: 'estimated a remaining time before any transfer time passed',
    );

    report(0.5);
    await tester.pump();
    expect(find.text('50%'), findsOneWidget);

    report(1);
    await tester.pump();
    expect(find.text('100%'), findsOneWidget);
    expect(
      _estimate(tester),
      'Upload sent. Waiting for the machine to verify it.',
    );
    expect(find.textContaining('Staged'), findsNothing);

    machine.upload.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Updating firmware…'), findsNothing);
    expect(find.byKey(firmwareUploadProgressKey), findsNothing);
  });

  testWidgets('dismissing the local dialog still cancels the upload', (
    tester,
  ) async {
    final directory = Directory.systemTemp.createTempSync('firmware-pick-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final file = File('${directory.path}/firmware.bin')
      ..writeAsBytesSync(const [1, 2, 3, 4]);
    final picker = FilePickerPlatform.instance;
    FilePickerPlatform.instance = _FirmwarePicker(file.path);
    addTearDown(() => FilePickerPlatform.instance = picker);
    final machine = _UploadDe1();
    addTearDown(machine.dispose);
    await _pumpMachine(tester, machine);

    await _openLocalUpload(tester);
    expect(find.text('Updating firmware…'), findsOneWidget);

    await tester.tapAt(const Offset(4, 4));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(machine.cancels, 1);
    expect(find.text('Updating firmware…'), findsNothing);
    expect(find.text('Firmware update failed'), findsNothing);
  });
}

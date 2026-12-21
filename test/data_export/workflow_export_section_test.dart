import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/data/profile.dart';
import 'package:reaprime/src/models/data/workflow.dart';
import 'package:reaprime/src/models/data/workflow_context.dart';
import 'package:reaprime/src/services/webserver/data_export/data_export_section.dart';
import 'package:reaprime/src/services/webserver/data_export/workflow_export_section.dart';

import '../helpers/mock_device_discovery_service.dart';
import '../helpers/workflow_import_mock_de1.dart';
import 'streaming_test_helpers.dart';

Workflow _makeWorkflow({String id = 'wf-1', String name = 'Test Workflow'}) {
  return Workflow(
    id: id,
    name: name,
    description: 'Test Description',
    profile: Profile(
      version: '2',
      title: 'Test Profile',
      author: 'Test Author',
      notes: '',
      beverageType: BeverageType.espresso,
      steps: [
        ProfileStepPressure(
          name: 'pour',
          transition: TransitionType.fast,
          volume: 100,
          seconds: 30,
          temperature: 93,
          sensor: TemperatureSensor.coffee,
          pressure: 9,
        ),
      ],
      tankTemperature: 0.0,
      targetWeight: 36.0,
      targetVolumeCountStart: 0,
    ),
    context: WorkflowContext(targetDoseWeight: 18.0, targetYield: 36.0),
    steamSettings: SteamSettings.defaults(),
    hotWaterData: HotWaterData.defaults(),
    rinseData: RinseData.defaults(),
  );
}

void main() {
  group('WorkflowExportSection', () {
    test('exports the current workflow as a single JSON value', () async {
      final controller = WorkflowController()..setWorkflow(_makeWorkflow());
      final section = WorkflowExportSection(controller: controller);

      final sink = CapturingJsonSink();
      await section.exportJson(sink);
      final decoded = jsonDecode(sink.json) as Map<String, dynamic>;
      expect(decoded['id'], 'wf-1');
      expect(decoded['name'], 'Test Workflow');
    });

    test('imports a valid workflow regardless of strategy', () async {
      final controller = WorkflowController()..setWorkflow(_makeWorkflow());
      final section = WorkflowExportSection(controller: controller);

      final updated = _makeWorkflow(id: 'wf-2', name: 'New Workflow');
      for (final strategy in [
        ConflictStrategy.skip,
        ConflictStrategy.overwrite,
      ]) {
        final result = await importSectionJson(
          section,
          jsonEncode(updated.toJson()),
          strategy,
        );
        expect(result.imported, 1);
        expect(controller.currentWorkflow.name, 'New Workflow');
      }
    });

    test('reports an error for invalid workflow data', () async {
      final section = WorkflowExportSection(controller: WorkflowController());
      final result = await importSectionJson(
        section,
        '{"id": 1}',
        ConflictStrategy.skip,
      );
      expect(result.errors, hasLength(1));
    });

    test('rejects malformed JSON with a section error', () async {
      final section = WorkflowExportSection(controller: WorkflowController());
      final result = await importSectionJson(
        section,
        '{"id": ',
        ConflictStrategy.skip,
      );
      expect(result.errors, hasLength(1));
      expect(result.imported, 0);
    });

    test('round-trips correctly', () async {
      final controller = WorkflowController()..setWorkflow(_makeWorkflow());
      final section = WorkflowExportSection(controller: controller);

      final sink = CapturingJsonSink();
      await section.exportJson(sink);

      final imported = WorkflowController();
      final importSection = WorkflowExportSection(controller: imported);
      await importSectionJson(importSection, sink.json, ConflictStrategy.skip);
      expect(
        imported.currentWorkflow.toJson(),
        controller.currentWorkflow.toJson(),
      );
    });

    group('connected DE1 synchronization on backup restore', () {
      late DeviceController deviceController;
      late De1Controller de1Controller;
      late WorkflowController workflowController;
      late WorkflowImportMockDe1 machine;
      late Workflow initial;

      setUp(() async {
        initial = workflowWith();
        deviceController = DeviceController([MockDeviceDiscoveryService()]);
        await deviceController.initialize();
        workflowController = WorkflowController()..setWorkflow(initial);
        de1Controller = De1Controller(controller: deviceController);
        wireWorkflowImports(workflowController, de1Controller);
        machine = WorkflowImportMockDe1(initialWorkflow: initial);
        await connectWorkflowImportDe1(de1Controller, machine);
        machine.clearRecordedWrites();
      });

      tearDown(() async {
        await de1Controller.dispose();
        await machine.dispose();
        deviceController.dispose();
      });

      test('restoring the workflow section updates the connected idle DE1 without reconnect', () async {
        final section = WorkflowExportSection(controller: workflowController);
        final updated = workflowWith(
          id: 'wf-2',
          name: 'Restored Workflow',
          steamDuration: 42,
          steamFlow: 2.0,
        );

        final result = await importSectionJson(
          section,
          jsonEncode(updated.toJson()),
          ConflictStrategy.overwrite,
        );

        expect(result.imported, 1);
        expect(result.errors, isEmpty);
        expect(workflowController.currentWorkflow.name, 'Restored Workflow');
        expect(workflowController.currentWorkflow.steamSettings.duration, 42);

        await pumpEventQueue(times: 30);

        expect(machine.currentShotSettings.targetSteamDuration, 42);
        expect(machine.actualSteamFlow, 2.0);
        expect(machine.currentShotSettings.targetSteamTemp, 150);
        expect(machine.writeCounts['steamFlow'], 1);
        expect(machine.writeCounts['shotSettings'], 1);
        expect(machine.writeCounts['hotWaterFlow'], isNull);
        expect(machine.writeCounts['flushFlow'], isNull);
        expect(machine.writeCounts['flushTimeout'], isNull);
      });

      test(
        'restoring an unchanged workflow causes no machine writes',
        () async {
          final section = WorkflowExportSection(controller: workflowController);
          final result = await importSectionJson(
            section,
            jsonEncode(initial.toJson()),
            ConflictStrategy.overwrite,
          );

          expect(result.imported, 1);
          await pumpEventQueue(times: 30);
          expect(machine.writes, isEmpty);
        },
      );

      test(
        'invalid workflow backup is rejected without machine writes',
        () async {
          final section = WorkflowExportSection(controller: workflowController);
          final result = await importSectionJson(
            section,
            '{"id": 1}',
            ConflictStrategy.overwrite,
          );

          expect(result.errors, hasLength(1));
          expect(result.imported, 0);
          await pumpEventQueue(times: 30);
          expect(machine.writes, isEmpty);
          expect(workflowController.currentWorkflow.toJson(), initial.toJson());
        },
      );

      test('a machine write failure is logged while the restored workflow stays imported', () async {
        final records = <LogRecord>[];
        final previousLevel = Logger.root.level;
        Logger.root.level = Level.ALL;
        final subscription = Logger.root.onRecord.listen(records.add);
        addTearDown(() {
          subscription.cancel();
          Logger.root.level = previousLevel;
        });
        machine.failNext('steamFlow');
        final section = WorkflowExportSection(controller: workflowController);
        final updated = workflowWith(
          id: 'wf-fail',
          name: 'Restored Failure',
          steamDuration: 42,
        );

        final result = await importSectionJson(
          section,
          jsonEncode(updated.toJson()),
          ConflictStrategy.overwrite,
        );

        expect(result.imported, 1);
        expect(result.errors, isEmpty);
        expect(workflowController.currentWorkflow.steamSettings.duration, 42);
        await pumpEventQueue(times: 30);
        expect(machine.currentShotSettings.targetSteamDuration, 50);
        expect(machine.writeCounts['steamFlow'], 1);
        expect(
          records.any(
            (record) =>
                record.loggerName == 'De1Controller' &&
                record.level >= Level.WARNING &&
                (record.error?.toString().contains('Injected') ?? false),
          ),
          isTrue,
        );
      });
    });
  });
}

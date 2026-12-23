import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/de1_controller.dart';
import 'package:reaprime/src/controllers/device_controller.dart';
import 'package:reaprime/src/models/device/de1_interface.dart';
import 'package:reaprime/src/models/device/device_implementation.dart';
import 'package:reaprime/src/models/device/impl/de1/de1.models.dart';
import 'package:reaprime/src/models/device/impl/de1/unified_de1/unified_de1.dart';
import 'package:reaprime/src/models/device/impl/mock_de1/mock_de1.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:reaprime/src/notifications/de1_firmware_notifications.dart';
import 'package:reaprime/src/notifications/native_notification.dart';
import 'package:reaprime/src/notifications/notification_actions.dart';
import 'package:reaprime/src/notifications/notification_center.dart';
import 'package:reaprime/src/notifications/notification_overlay.dart';
import 'package:rxdart/rxdart.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_ble_transport.dart';

class _TestDe1Controller extends De1Controller {
  _TestDe1Controller({bool sync = false})
    : subject = BehaviorSubject<De1Interface?>.seeded(null, sync: sync),
      super(controller: DeviceController(const []));

  final BehaviorSubject<De1Interface?> subject;
  De1Interface? _current;
  int _generation = 0;

  @override
  Stream<De1Interface?> get de1 => subject.stream;

  @override
  De1Interface? get connectedDe1OrNull => _current;

  @override
  int get connectionGeneration => _generation;

  void connect(De1Interface? machine) {
    _generation++;
    _current = machine;
    subject.add(machine);
  }

  void bumpGenerationOnly() {
    _generation++;
  }

  @override
  Future<void> dispose() async {
    await subject.close();
    await super.dispose();
  }
}

class _ReportedDe1 extends UnifiedDe1 {
  _ReportedDe1({
    required this.reportedModel,
    required this.reportedSerial,
    required this.reportedBuild,
    this.bengleImplementation = false,
  }) : super(transport: FakeBleTransport());

  final int? reportedModel;
  final String reportedSerial;
  final String reportedBuild;
  final bool bengleImplementation;

  @override
  int? get rawModelValue => reportedModel;

  @override
  MachineInfo get rawMachineInfo => MachineInfo(
    version: reportedBuild,
    model: reportedModel == null
        ? 'Unknown'
        : DecentMachineModel.fromInt(reportedModel!).name,
    serialNumber: reportedSerial,
    groupHeadControllerPresent: false,
    extra: const {},
  );

  @override
  DeviceImplementation get implementation => bengleImplementation
      ? DeviceImplementation.bengle
      : DeviceImplementation.unifiedDe1;
}

List<NativeNotification> _de1Notices(NotificationCenter center) => center.value
    .where(
      (notice) =>
          notice.namespace == NotificationNamespace.host &&
          notice.sourceId == De1FirmwareNotifications.sourceId,
    )
    .toList();

Map<String, dynamic> _snapshot(SharedPreferences preferences) =>
    jsonDecode(preferences.getString(NotificationCenter.storageKey)!)
        as Map<String, dynamic>;

NativeNotification _hostNotice(String sourceId, String message) =>
    NativeNotification(
      namespace: NotificationNamespace.host,
      sourceId: sourceId,
      sourceName: 'Decaid',
      id: sourceId,
      message: message,
    );

NativeNotification _pluginNotice() => NativeNotification(
  namespace: NotificationNamespace.plugin,
  sourceId: 'plugin',
  sourceName: 'Plugin',
  id: 'condition',
  message: 'Plugin notice',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences preferences;
  late NotificationCenter center;
  late _TestDe1Controller fakeController;
  late De1Controller controller;
  De1FirmwareNotifications? notifications;

  void connect(De1Interface? machine) => fakeController.connect(machine);

  Future<({UnifiedDe1 machine, FakeBleTransport transport})> connectDe1({
    int model = 3,
    int serial = 12345,
    int build = 1300,
  }) async {
    final transport = FakeBleTransport()
      ..queueOnConnectResponses(
        v13Model: model,
        serialN: serial,
        cpuFirmwareBuild: build,
      );
    final machine = UnifiedDe1(transport: transport);
    addTearDown(machine.dispose);
    await machine.onConnect();
    return (machine: machine, transport: transport);
  }

  _ReportedDe1 reported({
    int? model = 3,
    String serial = '12345',
    String build = '1300',
    bool bengleImplementation = false,
  }) {
    final machine = _ReportedDe1(
      reportedModel: model,
      reportedSerial: serial,
      reportedBuild: build,
      bengleImplementation: bengleImplementation,
    );
    addTearDown(machine.dispose);
    return machine;
  }

  Future<De1FirmwareNotifications> start() async {
    final started = De1FirmwareNotifications(
      center: center,
      de1Controller: controller,
    );
    notifications = started;
    await started.settled;
    return started;
  }

  Future<void> restart() async {
    await notifications?.dispose();
    notifications = null;
    center.dispose();
    center = NotificationCenter(preferences: preferences);
    await controller.dispose();
    fakeController = _TestDe1Controller();
    controller = fakeController;
  }

  Future<void> waitUntil(bool Function() condition) async {
    for (var i = 0; i < 200; i++) {
      if (condition()) return;
      await pumpEventQueue(times: 1);
    }
    fail('Condition was not met');
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    center = NotificationCenter(preferences: preferences);
    fakeController = _TestDe1Controller();
    controller = fakeController;
    notifications = null;
  });

  tearDown(() async {
    await notifications?.dispose();
    notifications = null;
    await controller.dispose();
    center.dispose();
  });

  testWidgets(
    'adopted affected DE1 shows one native host notice without actions',
    (tester) async {
      final transport = FakeBleTransport()
        ..queueOnConnectResponses(
          v13Model: 3,
          serialN: 12345,
          cpuFirmwareBuild: 1300,
        );
      final machine = UnifiedDe1(transport: transport);
      final realController = De1Controller(
        controller: DeviceController(const []),
      );
      await controller.dispose();
      controller = realController;
      final actions = NotificationActions(
        center: center,
        onOpenAccount: () {},
        launch: (_) async => true,
      );
      addTearDown(actions.dispose);
      await tester.runAsync(() async {
        await machine.onConnect();
        await start();
        realController.adoptDevice(machine);
        await notifications!.settled;
        await realController.initSettled
            .firstWhere((generation) => generation != null)
            .timeout(const Duration(seconds: 5));
      });
      final notice = _de1Notices(center).single;
      expect(notice.namespace, NotificationNamespace.host);
      expect(notice.sourceId, De1FirmwareNotifications.sourceId);
      expect(notice.actions, isEmpty);
      expect(center.isConfirmed(notice), isTrue);
      expect(notice.message, contains('older than 1337'));
      expect(notice.message, contains('skip the first profile step'));
      expect(
        notice.message,
        contains('bundled profiles no longer include the workaround'),
      );
      expect(notice.message, contains('firmware 1358 or newer'));
      expect(notice.message, isNot(contains('12345')));
      expect(notice.id, isNot(contains('12345')));

      await tester.pumpWidget(
        ShadApp(
          home: Scaffold(
            floatingActionButton: NotificationBell(
              center: center,
              actions: actions,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.byTooltip('Notifications (1 unread)'));
        await Future<void>.delayed(Duration.zero);
        await center.settled;
      });
      await tester.pumpAndSettle();
      expect(
        find.textContaining(
          'bundled profiles no longer include the workaround',
        ),
        findsOneWidget,
      );
      expect(find.text('Awaiting confirmation'), findsNothing);
      expect(find.textContaining('12345'), findsNothing);
      expect(
        find.widgetWithText(ShadButton, 'Go to notification center'),
        findsOneWidget,
      );
      expect(find.byType(ShadButton), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test('detection performs no extra machine I/O and eligibility covers boundaries and exclusions', () async {
    final connection = await connectDe1(model: 3, serial: 12345, build: 1300);
    final writes = connection.transport.writes.length;
    final firmwareMapReads = connection.transport.firmwareMapReadCalls;
    await start();
    connect(connection.machine);
    await notifications!.settled;
    expect(_de1Notices(center), hasLength(1));
    expect(connection.transport.writes.length, writes);
    expect(connection.transport.firmwareMapReadCalls, firmwareMapReads);
    expect(_de1Notices(center).single.actions, isEmpty);

    Future<void> expectNoNotice(De1Interface machine) async {
      connect(machine);
      await notifications!.settled;
      expect(_de1Notices(center), isEmpty);
      connect(null);
      await notifications!.settled;
    }

    var serial = 31000;
    for (final model in [1, 2, 4, 5, 6, 7]) {
      final eligible = await connectDe1(
        model: model,
        serial: ++serial,
        build: model == 7 ? 1336 : 1300,
      );
      connect(eligible.machine);
      await notifications!.settled;
      expect(_de1Notices(center), hasLength(1), reason: 'model $model');
      connect(null);
      await notifications!.settled;
    }
    for (final build in [0, -1, 1337, 1338, 1358]) {
      final excluded = await connectDe1(
        model: 3,
        serial: ++serial,
        build: build,
      );
      await expectNoNotice(excluded.machine);
    }
    for (final model in [0, 8, 127, 128, 129, 999]) {
      final excluded = await connectDe1(
        model: model,
        serial: ++serial,
        build: 1300,
      );
      await expectNoNotice(excluded.machine);
    }
    final noRawSerial = await connectDe1(model: 3, serial: 0, build: 1300);
    noRawSerial.machine.applyEffectiveIdentity(
      serial: '54321',
      model: DecentMachineModel.DE1Pro.name,
    );
    await expectNoNotice(noRawSerial.machine);
    final noRawModel = await connectDe1(model: 0, serial: 54322, build: 1300);
    noRawModel.machine.applyEffectiveIdentity(
      serial: '54322',
      model: DecentMachineModel.DE1Pro.name,
    );
    await expectNoNotice(noRawModel.machine);
    for (final invalidSerial in [
      '0',
      'mock-de1',
      'mock-bengle',
      '',
      '-5',
      '00123',
      'FFFFFFFF',
      'ffffffff',
      '2147483648',
      '4294967295',
    ]) {
      await expectNoNotice(reported(serial: invalidSerial));
    }
    var reportedSerial = 41000;
    for (final invalidBuild in ['', '0', '-1', '1300x', '01300']) {
      await expectNoNotice(
        reported(serial: '${++reportedSerial}', build: invalidBuild),
      );
    }
    await expectNoNotice(reported(serial: '${++reportedSerial}', model: 0));
    await expectNoNotice(reported(serial: '${++reportedSerial}', model: 128));
    await expectNoNotice(reported(serial: '${++reportedSerial}', model: null));
    await expectNoNotice(
      reported(serial: '${++reportedSerial}', bengleImplementation: true),
    );
    final mock = MockDe1();
    addTearDown(mock.dispose);
    await expectNoNotice(mock);
  });

  test('one notice per machine across duplicates, reconnect, disconnect and restart', () async {
    await start();
    final connection = await connectDe1(model: 3, serial: 12345, build: 1300);
    connect(connection.machine);
    await notifications!.settled;
    expect(_de1Notices(center), hasLength(1));
    expect(center.unreadCount, 1);

    connect(connection.machine);
    connect(connection.machine);
    await notifications!.settled;
    expect(_de1Notices(center), hasLength(1));

    connect(null);
    await notifications!.settled;
    expect(_de1Notices(center), isEmpty);
    connect(connection.machine);
    await notifications!.settled;
    expect(_de1Notices(center), isEmpty);
    expect(center.unreadCount, 0);
    expect(_snapshot(preferences)['de1FirmwareSeen'], isNotEmpty);

    await restart();
    await start();
    expect(_de1Notices(center), isEmpty);
    connect(connection.machine);
    await notifications!.settled;
    expect(_de1Notices(center), isEmpty);
    expect(center.unreadCount, 0);
  });

  test('second affected DE1 gets its own nudge and seen machines are not re-nudged', () async {
    await start();
    final first = await connectDe1(model: 3, serial: 11111, build: 1300);
    connect(first.machine);
    await notifications!.settled;
    final firstId = _de1Notices(center).single.id;

    final second = await connectDe1(model: 3, serial: 22222, build: 1300);
    connect(second.machine);
    await notifications!.settled;
    final secondId = _de1Notices(center).single.id;
    expect(secondId, isNot(firstId));
    expect(center.unreadCount, 1);
    expect((_snapshot(preferences)['de1FirmwareSeen'] as List), hasLength(2));

    connect(first.machine);
    await notifications!.settled;
    expect(_de1Notices(center), isEmpty);
    connect(second.machine);
    await notifications!.settled;
    expect(_de1Notices(center), isEmpty);
    expect(center.unreadCount, 0);
  });

  test('disconnect, unaffected firmware and restart hide stale notices while preserving plugin history', () async {
    await center.publish(_pluginNotice());
    await center.markRead(center.value);
    await start();
    final affected = await connectDe1(model: 3, serial: 12345, build: 1300);
    connect(affected.machine);
    await notifications!.settled;
    expect(_de1Notices(center), hasLength(1));
    connect(null);
    await notifications!.settled;
    expect(_de1Notices(center), isEmpty);
    expect(center.value.single.sourceId, 'plugin');

    connect(affected.machine);
    await notifications!.settled;
    expect(_de1Notices(center), isEmpty);

    final second = await connectDe1(model: 3, serial: 22222, build: 1300);
    connect(second.machine);
    await notifications!.settled;
    expect(_de1Notices(center), hasLength(1));
    final unaffected = await connectDe1(model: 3, serial: 54321, build: 1337);
    connect(unaffected.machine);
    await notifications!.settled;
    expect(_de1Notices(center), isEmpty);
    expect(center.value.single.sourceId, 'plugin');

    await restart();
    await start();
    expect(_de1Notices(center), isEmpty);
    expect(center.value.single.sourceId, 'plugin');
    expect(center.unreadCount, 0);
    connect(second.machine);
    await notifications!.settled;
    expect(_de1Notices(center), isEmpty);
  });

  test('both host arrival orders coexist with account and update notices and reject a third host', () async {
    await center.publish(_hostNotice('account-migration', 'Account notice'));
    await center.publish(_hostNotice('app-update', 'Update notice'));
    await start();
    final first = await connectDe1(model: 3, serial: 12345, build: 1300);
    connect(first.machine);
    await notifications!.settled;
    expect(center.value.map((notice) => notice.sourceId).toSet(), {
      'account-migration',
      'app-update',
      De1FirmwareNotifications.sourceId,
    });
    await expectLater(
      center.publish(_hostNotice('third-host', 'Third host notice')),
      throwsA(isA<NotificationCapacityException>()),
    );

    await center.removeSource(NotificationNamespace.host, 'account-migration');
    await center.removeSource(NotificationNamespace.host, 'app-update');
    await center.removeSource(
      NotificationNamespace.host,
      De1FirmwareNotifications.sourceId,
    );
    await center.publish(_pluginNotice());
    final second = await connectDe1(model: 3, serial: 22222, build: 1300);
    connect(second.machine);
    await notifications!.settled;
    await center.publish(_hostNotice('account-migration', 'Account notice'));
    await center.publish(_hostNotice('app-update', 'Update notice'));
    expect(center.value.map((notice) => notice.sourceId).toSet(), {
      'plugin',
      De1FirmwareNotifications.sourceId,
      'account-migration',
      'app-update',
    });
    expect(
      center.value
          .where(
            (notice) => notice.sourceId != De1FirmwareNotifications.sourceId,
          )
          .map((notice) => notice.sourceId),
      ['plugin', 'account-migration', 'app-update'],
    );
    await expectLater(
      center.publish(_hostNotice('third-host', 'Third host notice')),
      throwsA(isA<NotificationCapacityException>()),
    );
  });

  test('restore keeps host and plugin read state and seen tokens without restoring DE1 warning', () async {
    await center.publish(_pluginNotice());
    await start();
    final connection = await connectDe1(model: 3, serial: 12345, build: 1300);
    connect(connection.machine);
    await notifications!.settled;
    await center.publish(_hostNotice('account-migration', 'Account notice'));
    await center.publish(_hostNotice('app-update', 'Update notice'));
    await center.markRead(center.value);
    final snapshot = _snapshot(preferences);
    expect(
      (snapshot['notices'] as List).map(
        (notice) => (notice as Map)['sourceId'],
      ),
      ['plugin', 'account-migration', 'app-update'],
    );
    expect(snapshot['de1FirmwareSeen'], isNotEmpty);
    expect(
      preferences.getKeys().where(
        (key) => key.contains('de1FirmwareNoticeSeen'),
      ),
      isEmpty,
    );

    await restart();
    await start();
    expect(center.unreadCount, 0);
    expect(center.value.map((notice) => notice.sourceId), [
      'plugin',
      'account-migration',
      'app-update',
    ]);
    connect(connection.machine);
    await notifications!.settled;
    expect(_de1Notices(center), isEmpty);
  });

  test('failed persistence keeps delivery in memory, avoids duplicates and retries on next save', () async {
    var fail = false;
    center.dispose();
    center = NotificationCenter(
      preferences: preferences,
      save: (snapshot) async {
        if (fail) return false;
        return preferences.setString(NotificationCenter.storageKey, snapshot);
      },
    );
    await center.publish(_hostNotice('account-migration', 'Account notice'));
    await center.markRead(center.value);
    await start();
    final connection = await connectDe1(model: 3, serial: 12345, build: 1300);
    fail = true;
    connect(connection.machine);
    await notifications!.settled;
    expect(_de1Notices(center), hasLength(1));
    expect(center.unreadCount, 1);
    expect(center.error, isNotNull);
    expect(center.value.first.sourceId, 'account-migration');
    expect(_snapshot(preferences)['de1FirmwareSeen'], isNull);

    connect(connection.machine);
    await notifications!.settled;
    expect(_de1Notices(center), hasLength(1));
    expect(center.unreadCount, 1);

    fail = false;
    await center.markRead(center.value);
    expect(center.unreadCount, 0);
    expect(_snapshot(preferences)['de1FirmwareSeen'], isNotEmpty);

    await restart();
    await start();
    expect(_de1Notices(center), isEmpty);
    connect(connection.machine);
    await notifications!.settled;
    expect(_de1Notices(center), isEmpty);
  });

  test('failed persistence does not suppress a future launch', () async {
    var fail = true;
    center.dispose();
    center = NotificationCenter(
      preferences: preferences,
      save: (snapshot) async {
        if (fail) return false;
        return preferences.setString(NotificationCenter.storageKey, snapshot);
      },
    );
    await start();
    final connection = await connectDe1(model: 3, serial: 12345, build: 1300);
    connect(connection.machine);
    await notifications!.settled;
    expect(_de1Notices(center), hasLength(1));
    expect(preferences.getString(NotificationCenter.storageKey), isNull);

    fail = false;
    await restart();
    await start();
    connect(connection.machine);
    await notifications!.settled;
    expect(_de1Notices(center), hasLength(1));
  });

  test('stale warning hides during a blocked unrelated save and is not resurrected', () async {
    final snapshots = <String>[];
    Completer<void>? hold;
    addTearDown(() {
      if (hold != null && !hold.isCompleted) hold.complete();
    });
    center.dispose();
    center = NotificationCenter(
      preferences: preferences,
      save: (snapshot) async {
        snapshots.add(snapshot);
        final pending = hold;
        if (pending != null) await pending.future;
        return true;
      },
    );
    await start();
    final affected = await connectDe1(model: 3, serial: 12345, build: 1300);
    connect(affected.machine);
    await notifications!.settled;
    expect(_de1Notices(center), hasLength(1));

    hold = Completer<void>();
    final accountWrite = center.publish(
      _hostNotice('account-migration', 'Account notice'),
    );
    await waitUntil(() => snapshots.length == 2);
    final unaffected = await connectDe1(model: 3, serial: 22222, build: 1337);
    connect(unaffected.machine);
    await pumpEventQueue();
    expect(_de1Notices(center), isEmpty);

    hold.complete();
    await accountWrite;
    await notifications!.settled;
    expect(_de1Notices(center), isEmpty);
    expect(center.value.map((notice) => notice.sourceId), [
      'account-migration',
    ]);
  });

  test(
    'failed storage does not keep an obsolete visible notice when hiding it',
    () async {
      var fail = false;
      var saves = 0;
      center.dispose();
      center = NotificationCenter(
        preferences: preferences,
        save: (snapshot) async {
          saves++;
          if (fail) return false;
          return preferences.setString(NotificationCenter.storageKey, snapshot);
        },
      );
      await center.publish(_pluginNotice());
      await start();
      final connection = await connectDe1(model: 3, serial: 12345, build: 1300);
      connect(connection.machine);
      await notifications!.settled;
      expect(_de1Notices(center), hasLength(1));
      final savesBeforeHide = saves;
      fail = true;
      connect(null);
      await notifications!.settled;
      expect(_de1Notices(center), isEmpty);
      expect(center.value.single.sourceId, 'plugin');
      expect(saves, savesBeforeHide);
      expect(center.error, isNull);
    },
  );

  test('duplicate event during a delayed save displays one notice and records seen once', () async {
    final gate = Completer<void>();
    addTearDown(() {
      if (!gate.isCompleted) gate.complete();
    });
    final snapshots = <String>[];
    center.dispose();
    center = NotificationCenter(
      preferences: preferences,
      save: (snapshot) async {
        snapshots.add(snapshot);
        if (snapshots.length == 1) await gate.future;
        return true;
      },
    );
    await start();
    final connection = await connectDe1(model: 3, serial: 12345, build: 1300);
    connect(connection.machine);
    await waitUntil(() => snapshots.length == 1);
    expect(_de1Notices(center), hasLength(1));
    connect(connection.machine);
    await pumpEventQueue();
    gate.complete();
    await notifications!.settled;
    expect(_de1Notices(center), hasLength(1));
    expect(center.unreadCount, 1);
    expect(snapshots, hasLength(1));
    expect(jsonDecode(snapshots.single)['de1FirmwareSeen'], hasLength(1));
  });

  test(
    'delayed save hides warning immediately and keeps delivered seen history',
    () async {
      final gate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      final snapshots = <String>[];
      center.dispose();
      center = NotificationCenter(
        preferences: preferences,
        save: (snapshot) async {
          snapshots.add(snapshot);
          if (snapshots.length == 1) await gate.future;
          return true;
        },
      );
      await start();
      final affected = await connectDe1(model: 3, serial: 12345, build: 1300);
      connect(affected.machine);
      await waitUntil(() => snapshots.length == 1);
      expect(_de1Notices(center), hasLength(1));
      final unaffected = await connectDe1(model: 3, serial: 22222, build: 1337);
      connect(unaffected.machine);
      await pumpEventQueue();
      expect(_de1Notices(center), isEmpty);
      gate.complete();
      await notifications!.settled;
      expect(_de1Notices(center), isEmpty);
      expect(snapshots, hasLength(1));
      expect(jsonDecode(snapshots.single)['de1FirmwareSeen'], hasLength(1));

      connect(affected.machine);
      await notifications!.settled;
      expect(_de1Notices(center), isEmpty);
    },
  );

  test('stale event queued behind another save is rejected before persisting seen history', () async {
    final gate = Completer<void>();
    addTearDown(() {
      if (!gate.isCompleted) gate.complete();
    });
    final snapshots = <String>[];
    center.dispose();
    center = NotificationCenter(
      preferences: preferences,
      save: (snapshot) async {
        snapshots.add(snapshot);
        if (snapshots.length == 1) await gate.future;
        return true;
      },
    );
    await start();
    final write = center.publish(
      _hostNotice('account-migration', 'Account notice'),
    );
    await waitUntil(() => snapshots.length == 1);
    final affected = await connectDe1(model: 3, serial: 12345, build: 1300);
    final unaffected = await connectDe1(model: 3, serial: 22222, build: 1337);
    connect(affected.machine);
    await pumpEventQueue();
    connect(unaffected.machine);
    await pumpEventQueue();
    gate.complete();
    await write;
    await notifications!.settled;
    expect(_de1Notices(center), isEmpty);
    expect(snapshots, hasLength(1));

    connect(affected.machine);
    await notifications!.settled;
    expect(_de1Notices(center), hasLength(1));
  });

  test(
    'stale stream event and generation change before acceptance are ignored',
    () async {
      await start();
      final connection = await connectDe1(model: 3, serial: 12345, build: 1300);
      fakeController.subject.add(connection.machine);
      await notifications!.settled;
      expect(_de1Notices(center), isEmpty);

      await restart();
      await controller.dispose();
      fakeController = _TestDe1Controller(sync: true);
      controller = fakeController;
      await start();
      final second = await connectDe1(model: 3, serial: 22222, build: 1300);
      fakeController.connect(second.machine);
      fakeController.bumpGenerationOnly();
      await notifications!.settled;
      expect(_de1Notices(center), isEmpty);
    },
  );

  test('disposal cancels observation', () async {
    await start();
    final connection = await connectDe1(model: 3, serial: 12345, build: 1300);
    final disposal = notifications!.dispose();
    notifications = null;
    await disposal;
    expect(fakeController.subject.hasListener, isFalse);
    connect(connection.machine);
    await Future<void>.delayed(Duration.zero);
    expect(center.value, isEmpty);
  });
}

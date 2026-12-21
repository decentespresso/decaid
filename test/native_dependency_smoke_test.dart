import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/cli/native_dependency_smoke.dart';
import 'package:reaprime/src/services/serial/native_serial_smoke.dart';
import 'package:reaprime/src/services/storage/native_plugin_admission.dart';
import 'package:reaprime/src/services/storage/new_owner_recovery_owner.dart';
import 'package:reaprime/src/services/storage/new_owner_reset_journal.dart';

const _retained = NewOwnerResetRetainedConfiguration(
  preferredMachineId: 'synthetic-machine-a',
  preferredScaleId: 'usb-hds:any',
  skin: RetainedSkinReference(skinId: 'default', packageId: 'bundled:default'),
);

const _overrideValue = '/tmp/sp.dylib';

void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('native-dependency-check-');
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  Future<NewOwnerRecoveryStartup> openWithoutMarker() =>
      NewOwnerRecoveryStartup.open(recoveryDirectory: '${temp.path}/recovery');

  group('a passing run', () {
    test(
      'admits plugins before enumerating and reports only a count',
      () async {
        final harness = _Harness(openWithoutMarker);

        final exitCode = await harness.run(
          admitPlugins: () async {},
          listAvailablePorts: () async => const ['cu.usb-A', 'cu.usb-B'],
        );

        expect(exitCode, 0);
        expect(harness.calls, ['open', 'admit', 'list']);
        expect(harness.out, hasLength(1));
        expect(
          harness.out.single,
          startsWith(nativeDependencyCheckPassedPrefix),
        );
        expect(harness.out.single, contains('2'));
        expect(harness.out.single, isNot(contains('cu.usb-A')));
        expect(harness.err, isEmpty);
      },
    );

    test(
      'accepts a genuinely empty inventory after confirming the raw status',
      () async {
        final harness = _Harness(openWithoutMarker);

        final exitCode = await harness.run(
          admitPlugins: () async {},
          listAvailablePorts: () async => const <String>[],
          confirmRawListStatus: () async {},
        );

        expect(exitCode, 0);
        expect(harness.calls, ['open', 'admit', 'list', 'confirm']);
        expect(
          harness.out.single,
          startsWith(nativeDependencyCheckPassedPrefix),
        );
        expect(harness.out.single, contains('0'));
        expect(harness.err, isEmpty);
      },
    );
  });

  group('a failing run', () {
    test(
      'fails closed when the resolver override is in the environment',
      () async {
        final harness = _Harness(openWithoutMarker);

        final exitCode = await harness.run(
          environment: {
            nativeSerialOverrideEnvironmentVariable: _overrideValue,
          },
          admitPlugins: () async {},
          listAvailablePorts: () async => const <String>[],
        );

        expect(exitCode, 1);
        expect(harness.calls, isEmpty);
        expect(
          harness.out.single,
          startsWith(nativeDependencyCheckFailedPrefix),
        );
        expect(
          harness.out.single,
          contains(nativeSerialOverrideEnvironmentVariable),
        );
        expect(harness.out.single, isNot(contains(_overrideValue)));
        expect(harness.err, isEmpty);
      },
    );

    test('refused recovery fails without admitting or enumerating', () async {
      final recoveryDirectory = Directory('${temp.path}/blocked')
        ..createSync(recursive: true);
      NewOwnerResetJournal(
          NewOwnerResetJournalFileStore(
            File('${recoveryDirectory.path}/$newOwnerResetJournalFileName'),
          ),
          processSessionId: 'process-1',
          authority: NewOwnerResetJournalLease(),
        )
        ..load()
        ..beginReset(retained: _retained)
        ..completeStage(NewOwnerResetStage.deletion);

      final harness = _Harness(
        () => NewOwnerRecoveryStartup.open(
          recoveryDirectory: recoveryDirectory.path,
          processSessionId: 'process-1',
        ),
      );

      final exitCode = await harness.run(
        admitPlugins: () async {},
        listAvailablePorts: () async => const <String>[],
      );

      expect(exitCode, 1);
      expect(harness.calls, ['open']);
      expect(harness.out.single, startsWith(nativeDependencyCheckFailedPrefix));
      expect(harness.out.single, contains('resetInProgress'));
      expect(harness.err.single, contains('resetInProgress'));
      expect(
        File(
          '${recoveryDirectory.path}/'
          '${newOwnerRecoveryClaimFileName('process-1')}',
        ).existsSync(),
        isFalse,
        reason: 'the check must release the recovery ownership it took',
      );
    });

    test('a recovery startup failure fails the check', () async {
      final harness = _Harness(
        () => throw StateError('recovery directory is unreadable'),
      );

      final exitCode = await harness.run(
        admitPlugins: () async {},
        listAvailablePorts: () async => const <String>[],
      );

      expect(exitCode, 1);
      expect(harness.calls, ['open']);
      expect(harness.out.single, contains('recovery directory is unreadable'));
      expect(harness.err.single, contains('recovery directory is unreadable'));
    });

    test('a failing recovery release fails the check', () async {
      final harness = _Harness(() async {
        final startup = await openWithoutMarker();
        startup.releaseInterleaving = () =>
            throw StateError('claim removal is blocked');
        return startup;
      });

      final exitCode = await harness.run(
        admitPlugins: () async {},
        listAvailablePorts: () async => const ['cu.usb-A'],
      );

      expect(exitCode, 1);
      expect(harness.calls, ['open', 'admit', 'list']);
      expect(harness.out.single, contains('claim removal is blocked'));
      expect(harness.out.single, startsWith(nativeDependencyCheckFailedPrefix));
    });

    test('refused native plugin admission fails without enumerating', () async {
      final harness = _Harness(openWithoutMarker);

      final exitCode = await harness.run(
        admitPlugins: () async =>
            throw const NativePluginAdmissionException('no admission channel'),
        listAvailablePorts: () async => const <String>[],
      );

      expect(exitCode, 1);
      expect(harness.calls, ['open', 'admit']);
      expect(harness.out.single, contains('native plugin admission failed'));
      expect(harness.out.single, contains('no admission channel'));
    });

    test(
      'enumeration failure fails without confirming the raw status',
      () async {
        final harness = _Harness(openWithoutMarker);

        final exitCode = await harness.run(
          admitPlugins: () async {},
          listAvailablePorts: () async =>
              throw StateError('availablePorts is unavailable'),
        );

        expect(exitCode, 1);
        expect(harness.calls, ['open', 'admit', 'list']);
        expect(harness.out.single, contains('serial enumeration failed'));
        expect(harness.out.single, contains('availablePorts is unavailable'));
      },
    );

    test(
      'an empty inventory with a nonzero raw status fails the check',
      () async {
        final harness = _Harness(openWithoutMarker);

        final exitCode = await harness.run(
          admitPlugins: () async {},
          listAvailablePorts: () async => const <String>[],
          confirmRawListStatus: () async =>
              throw const NativeSerialEnumerationException(-2),
        );

        expect(exitCode, 1);
        expect(harness.calls, ['open', 'admit', 'list', 'confirm']);
        expect(harness.out.single, contains('-2'));
      },
    );
  });

  group('fail-closed preflight', () {
    test('accepts an absent override', () {
      expect(
        nativeDependencyCheckRejection(
          overrideDefinedInBuild: false,
          simulateDefinedInBuild: false,
          overrideEnvironmentValue: null,
        ),
        isNull,
      );
    });

    test('accepts an empty launch variable', () {
      expect(
        nativeDependencyCheckRejection(
          overrideDefinedInBuild: false,
          simulateDefinedInBuild: false,
          overrideEnvironmentValue: '',
        ),
        isNull,
      );
    });

    test('rejects a non-empty launch variable without echoing its value', () {
      final reason = nativeDependencyCheckRejection(
        overrideDefinedInBuild: false,
        simulateDefinedInBuild: false,
        overrideEnvironmentValue: _overrideValue,
      );

      expect(reason, contains(nativeSerialOverrideEnvironmentVariable));
      expect(reason, isNot(contains(_overrideValue)));
    });

    test('rejects a compile-time override define', () {
      expect(
        nativeDependencyCheckRejection(
          overrideDefinedInBuild: true,
          simulateDefinedInBuild: false,
          overrideEnvironmentValue: null,
        ),
        contains('compile time'),
      );
    });

    test('rejects a simulated build', () {
      expect(
        nativeDependencyCheckRejection(
          overrideDefinedInBuild: false,
          simulateDefinedInBuild: true,
          overrideEnvironmentValue: null,
        ),
        contains('simulated build'),
      );
    });
  });
}

final class _Harness {
  _Harness(this.open);

  final Future<NewOwnerRecoveryStartup> Function() open;
  final List<String> calls = [];
  final List<String> out = [];
  final List<String> err = [];

  Future<int> run({
    Map<String, String> environment = const {},
    Future<void> Function()? admitPlugins,
    Future<List<String>> Function()? listAvailablePorts,
    Future<void> Function()? confirmRawListStatus,
  }) => runNativeDependencyCheck(
    environment: environment,
    openRecoveryStartup: () async {
      calls.add('open');
      return open();
    },
    admitPlugins: () async {
      calls.add('admit');
      await admitPlugins?.call();
    },
    listAvailablePorts: () async {
      calls.add('list');
      return listAvailablePorts == null
          ? const <String>[]
          : await listAvailablePorts();
    },
    confirmRawListStatus: () async {
      calls.add('confirm');
      await confirmRawListStatus?.call();
    },
    writeLine: out.add,
    writeError: err.add,
  );
}

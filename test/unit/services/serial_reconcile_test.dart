import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/models/device/device.dart';
import 'package:reaprime/src/services/serial/serial_reconcile.dart';
import 'package:reaprime/src/services/serial/usb_ids.dart';

TrackedPortSnapshot _port(
  String path, {
  bool hds = false,
  bool present = true,
  ConnectionState state = ConnectionState.connected,
}) => TrackedPortSnapshot(
  path: path,
  isHdsSerial: hds,
  present: present,
  state: state,
);

void main() {
  group('planSerialReconcile — liveness gate', () {
    SerialReconcilePlan plan({
      required bool explicit,
      required int tick,
      int everyN = 3,
    }) => planSerialReconcile(
      explicitScan: explicit,
      livenessTick: tick,
      livenessEveryN: everyN,
      tracked: const [],
      hdsPaths: const {},
    );

    test('an explicit scan is always a liveness pass', () {
      expect(plan(explicit: true, tick: 1).livenessPass, isTrue);
      expect(plan(explicit: true, tick: 2).livenessPass, isTrue);
    });

    test('a timer reconcile is a liveness pass every Nth tick', () {
      expect(plan(explicit: false, tick: 1).livenessPass, isFalse);
      expect(plan(explicit: false, tick: 2).livenessPass, isFalse);
      expect(plan(explicit: false, tick: 3).livenessPass, isTrue);
      expect(plan(explicit: false, tick: 6).livenessPass, isTrue);
    });
  });

  group('planSerialReconcile — liveness releases', () {
    test(
      'releases a discovered (not-connected) HDS, keeps a connected one',
      () {
        final p = planSerialReconcile(
          explicitScan: true,
          livenessTick: 1,
          livenessEveryN: 3,
          tracked: [
            _port('/off', hds: true, state: ConnectionState.discovered),
            _port('/live', hds: true, state: ConnectionState.connected),
          ],
          hdsPaths: {'/off', '/live'},
        );
        expect(p.release, {'/off'});
        expect(p.reap, isEmpty, reason: 'a released path is not also reaped');
      },
    );

    test('does NOT release a CONNECTING HDS (would dispose mid-connect)', () {
      final p = planSerialReconcile(
        explicitScan: true,
        livenessTick: 1,
        livenessEveryN: 3,
        tracked: [
          _port('/connecting', hds: true, state: ConnectionState.connecting),
        ],
        hdsPaths: {'/connecting'},
      );
      expect(p.release, isEmpty);
      expect(p.reap, isEmpty);
    });

    test('a non-liveness pass releases nothing', () {
      final p = planSerialReconcile(
        explicitScan: false,
        livenessTick: 1,
        livenessEveryN: 3,
        tracked: [_port('/off', hds: true, state: ConnectionState.discovered)],
        hdsPaths: {'/off'},
      );
      expect(p.livenessPass, isFalse);
      expect(p.release, isEmpty);
    });

    test(
      'does not release a non-HDS device (it is reaped if disconnected)',
      () {
        final p = planSerialReconcile(
          explicitScan: true,
          livenessTick: 1,
          livenessEveryN: 3,
          tracked: [
            _port('/de1', hds: false, state: ConnectionState.disconnected),
          ],
          hdsPaths: const {},
        );
        expect(p.release, isEmpty);
        expect(p.reap, {'/de1'});
      },
    );
  });

  group('planSerialReconcile — reap + suppression', () {
    test('keeps a present, connected device', () {
      final p = planSerialReconcile(
        explicitScan: false,
        livenessTick: 1,
        livenessEveryN: 3,
        tracked: [_port('/de1', state: ConnectionState.connected)],
        hdsPaths: const {},
      );
      expect(p.reap, isEmpty);
      expect(p.suppressAdd, isEmpty);
    });

    test('a present self-disconnect is reaped and suppressed (anti-churn)', () {
      final p = planSerialReconcile(
        explicitScan: false,
        livenessTick: 1,
        livenessEveryN: 3,
        tracked: [
          _port('/s', present: true, state: ConnectionState.disconnected),
        ],
        hdsPaths: const {},
      );
      expect(p.reap, {'/s'});
      expect(p.suppressAdd, {'/s'});
      expect(p.suppressRemove, isEmpty);
      expect(p.hdsForget, isEmpty);
    });

    test('a vanished port is reaped, un-suppressed, and forgotten as HDS', () {
      final p = planSerialReconcile(
        explicitScan: false,
        livenessTick: 1,
        livenessEveryN: 3,
        tracked: [
          _port(
            '/gone',
            hds: true,
            present: false,
            state: ConnectionState.connected,
          ),
        ],
        hdsPaths: {'/gone'},
      );
      expect(p.reap, {'/gone'});
      expect(p.suppressRemove, contains('/gone'));
      expect(p.suppressAdd, isEmpty);
      expect(p.hdsForget, {'/gone'});
    });

    test('a liveness pass lifts HDS suppression, but a same-pass present '
        'self-disconnected HDS nets to suppressed (add wins)', () {
      final p = planSerialReconcile(
        explicitScan: true,
        livenessTick: 1,
        livenessEveryN: 3,
        tracked: [
          _port(
            '/x',
            hds: false,
            present: true,
            state: ConnectionState.disconnected,
          ),
        ],
        hdsPaths: {'/x', '/other'},
      );
      expect(p.suppressRemove, contains('/other'));
      expect(p.suppressAdd, contains('/x'));
      expect(p.suppressRemove, isNot(contains('/x')));
    });
  });

  group('hdsResuppressionPaths', () {
    test('suppresses a present, untracked (silent) HDS port', () {
      expect(
        hdsResuppressionPaths(
          hdsPaths: {'/a', '/b'},
          presentPorts: {'/a', '/b'},
          trackedPaths: {'/a'},
        ),
        {'/b'},
      );
    });

    test('does not suppress an absent HDS port', () {
      expect(
        hdsResuppressionPaths(
          hdsPaths: {'/a'},
          presentPorts: const {},
          trackedPaths: const {},
        ),
        isEmpty,
      );
    });
  });

  group('serialDevicesChanged', () {
    test('false for an identical set', () {
      expect(serialDevicesChanged({'a', 'b'}, {'b', 'a'}), isFalse);
    });
    test('true when a device is added or removed', () {
      expect(serialDevicesChanged({'a', 'b'}, {'a'}), isTrue);
      expect(serialDevicesChanged({'a'}, {'a', 'b'}), isTrue);
    });
  });

  group('serialPortMatchesCandidate', () {
    test('rejects Bluetooth transport', () {
      expect(
        serialPortMatchesCandidate(
          name: 'cu.usbmodem1',
          transport: 'Bluetooth',
        ),
        isFalse,
      );
    });
    test('accepts known productNames', () {
      expect(
        serialPortMatchesCandidate(
          name: 'COM5',
          transport: 'USB',
          productName: 'DE1',
        ),
        isTrue,
      );
      for (final productName in ['Bengle', 'Half Decent Scale']) {
        expect(
          serialPortMatchesCandidate(
            name: 'whatever',
            transport: 'Unknown',
            productName: productName,
          ),
          isTrue,
        );
      }
    });
    test('accepts unix usb-serial port names', () {
      for (final n in [
        'cu.usbmodem1',
        'ttyACM0',
        'ttyUSB0',
        'cu.wchusbserial',
      ]) {
        expect(
          serialPortMatchesCandidate(name: n, transport: 'USB'),
          isTrue,
          reason: n,
        );
      }
    });
    test('accepts a USB COM port, rejects a non-USB COM port', () {
      expect(
        serialPortMatchesCandidate(name: 'COM3', transport: 'USB'),
        isTrue,
      );
      expect(
        serialPortMatchesCandidate(name: 'COM3', transport: 'Native'),
        isFalse,
      );
    });
    test('rejects an unrelated port', () {
      expect(
        serialPortMatchesCandidate(
          name: 'cu.Bluetooth-Incoming',
          transport: 'Native',
        ),
        isFalse,
      );
    });
  });

  group('serial identity candidates', () {
    SerialPortMetadata metadata(
      String path, {
      int? vid,
      int? pid,
      String? serial,
      int? interfaceNumber,
      String? productName,
    }) => SerialPortMetadata(
      path: path,
      name: path.split('/').last,
      transport: 'USB',
      productName: productName,
      vid: vid,
      pid: pid,
      serial: serial,
      interfaceNumber: interfaceNumber,
    );

    test('canonicalId uses USB metadata or the path basename', () {
      expect(
        metadata(
          '/dev/cu.X',
          vid: 0x1234,
          pid: 0xabcd,
          serial: 'abc',
        ).canonicalId,
        'usb-1234-abcd-abc',
      );
      expect(metadata('/dev/ttyUSB0').canonicalId, 'serial-ttyUSB0');
    });

    test('interface numbers produce distinct IDs and candidates', () {
      final machine = metadata('/dev/ttyUSB0', vid: 1, pid: 2, serial: 'abc');
      final tap = metadata(
        '/dev/ttyUSB1',
        vid: 1,
        pid: 2,
        serial: 'abc',
        interfaceNumber: 1,
      );

      expect(tap.canonicalId, 'usb-1-2-abc-if01');
      expect(dedupeSerialCandidates([machine, tap]), [machine, tap]);
    });

    test('USB aliases collapse and prefer cu regardless of input order', () {
      final cu = metadata('/dev/cu.X', vid: 1, pid: 2, serial: 'abc');
      final tty = metadata('/dev/tty.X', vid: 1, pid: 2, serial: 'abc');

      for (final result in [
        dedupeSerialCandidates([tty, cu]),
        dedupeSerialCandidates([cu, tty]),
      ]) {
        expect(result, hasLength(1));
        expect(result.single.path, '/dev/cu.X');
        expect(result.single.canonicalId, 'usb-1-2-abc');
      }
    });

    test('same canonical USB ID collapses within one batch', () {
      final first = metadata('/dev/ttyUSB0', vid: 1, pid: 2, serial: 'abc');
      final second = metadata('/dev/ttyUSB1', vid: 1, pid: 2, serial: 'abc');

      expect(dedupeSerialCandidates([first, second]), [first]);
    });

    test('non-alias paths retain the first candidate', () {
      final first = metadata('/dev/COM5', vid: 1, pid: 2, serial: 'abc');
      final second = metadata('/dev/cu.X', vid: 1, pid: 2, serial: 'abc');

      expect(dedupeSerialCandidates([first, second]), [first]);
    });

    test('macOS aliases without USB metadata collapse and prefer cu', () {
      final cu = metadata('/dev/cu.X');
      final tty = metadata('/dev/tty.X');

      final result = dedupeSerialCandidates([tty, cu]);
      expect(result, hasLength(1));
      expect(result.single.path, '/dev/cu.X');
      expect(result.single.canonicalId, 'serial-cu.X');
    });

    test('mixed metadata macOS aliases collapse and keep the USB id', () {
      final cu = metadata('/dev/cu.X', vid: 1, pid: 2, serial: 'abc');
      final bareTty = metadata('/dev/tty.X');

      for (final batch in [
        [cu, bareTty],
        [bareTty, cu],
      ]) {
        final result = dedupeSerialCandidates(batch);
        expect(result, hasLength(1));
        expect(result.single.path, '/dev/cu.X');
        expect(result.single.canonicalId, 'usb-1-2-abc');
      }
    });

    test('positive Bengle interface wins over ambiguous metadata', () {
      final unknown = metadata(
        '/dev/ttyUSB0',
        vid: 0x2e8a,
        pid: 0x000a,
        serial: 'abc',
        productName: 'Bengle',
      );
      final primary = metadata(
        '/dev/ttyUSB1',
        vid: 0x2e8a,
        pid: 0x000a,
        serial: 'abc',
        interfaceNumber: 0,
        productName: 'Bengle',
      );

      for (final batch in [
        [unknown, primary],
        [primary, unknown],
      ]) {
        final result = dedupeSerialCandidates(batch);
        expect(result, hasLength(1));
        expect(result.single.path, primary.path);
        expect(result.single.interfaceNumber, 0);
      }
    });

    test('positive Bengle interface wins across distinct macOS cu aliases', () {
      final unknown = metadata(
        '/dev/cu.Unknown',
        vid: 0x2e8a,
        pid: 0x000a,
        serial: 'abc',
        productName: 'Bengle',
      );
      final primary = metadata(
        '/dev/cu.Primary',
        vid: 0x2e8a,
        pid: 0x000a,
        serial: 'abc',
        interfaceNumber: 0,
        productName: 'Bengle',
      );

      for (final batch in [
        [unknown, primary],
        [primary, unknown],
      ]) {
        final result = dedupeSerialCandidates(batch);
        expect(result, hasLength(1));
        expect(result.single.path, primary.path);
        expect(result.single.interfaceNumber, 0);
      }
    });

    test('unrelated product aliases preserve prior metadata precedence', () {
      final preferred = metadata(
        '/dev/cu.X',
        vid: 1,
        pid: 2,
        serial: 'de1',
        interfaceNumber: 0,
        productName: 'DE1',
      );
      final other = metadata(
        '/dev/tty.X',
        vid: 3,
        pid: 4,
        serial: 'bengle',
        interfaceNumber: 4,
        productName: 'Bengle',
      );

      final result = dedupeSerialCandidates([preferred, other]);

      expect(result, hasLength(1));
      expect(result.single.productName, 'DE1');
      expect(result.single.vid, 1);
      expect(result.single.pid, 2);
      expect(result.single.serial, 'de1');
      expect(result.single.interfaceNumber, 0);
    });

    test('unrelated product aliases retain partial USB merge behavior', () {
      final preferred = metadata(
        '/dev/cu.X',
        vid: 1,
        serial: 'preferred',
        productName: 'DE1',
      );
      final other = metadata(
        '/dev/tty.X',
        vid: 3,
        pid: 4,
        productName: 'Half Decent Scale',
      );

      final result = dedupeSerialCandidates([preferred, other]);

      expect(result, hasLength(1));
      expect(result.single.productName, 'DE1');
      expect(result.single.vid, 3);
      expect(result.single.pid, 4);
      expect(result.single.serial, isNull);
      expect(result.single.interfaceNumber, isNull);
    });

    test('missing product aliases retain the complete USB donor metadata', () {
      final preferred = metadata(
        '/dev/cu.X',
        vid: 0x2e8a,
        serial: 'partial',
        interfaceNumber: 4,
      );
      final other = metadata(
        '/dev/tty.X',
        vid: 0x1234,
        pid: 0x5678,
        serial: 'complete',
      );

      final result = dedupeSerialCandidates([preferred, other]);

      expect(result, hasLength(1));
      expect(result.single.path, preferred.path);
      expect(result.single.productName, isNull);
      expect(result.single.vid, other.vid);
      expect(result.single.pid, other.pid);
      expect(result.single.serial, other.serial);
      expect(result.single.interfaceNumber, other.interfaceNumber);
    });

    test('USB aliases preserve cu path and positive Bengle metadata', () {
      final cuUnknown = metadata(
        '/dev/cu.X',
        vid: 1,
        pid: 2,
        serial: 'abc',
        productName: 'Bengle',
      );
      final ttyPrimary = metadata(
        '/dev/tty.X',
        vid: 1,
        pid: 2,
        serial: 'abc',
        interfaceNumber: 0,
        productName: 'Bengle',
      );

      for (final batch in [
        [cuUnknown, ttyPrimary],
        [ttyPrimary, cuUnknown],
      ]) {
        final result = dedupeSerialCandidates(batch);
        expect(result, hasLength(1));
        expect(result.single.path, '/dev/cu.X');
        expect(result.single.interfaceNumber, 0);
      }
    });

    test('known Bengle auxiliary metadata wins over ambiguous aliases', () {
      final cuUnknown = metadata(
        '/dev/cu.X',
        vid: 1,
        pid: 2,
        serial: 'abc',
        productName: 'Bengle',
      );
      final ttyAuxiliary = metadata(
        '/dev/tty.X',
        vid: 1,
        pid: 2,
        serial: 'abc',
        interfaceNumber: 4,
        productName: 'Bengle',
      );

      final result = dedupeSerialCandidates([cuUnknown, ttyAuxiliary]);
      expect(result, hasLength(1));
      expect(result.single.path, '/dev/cu.X');
      expect(result.single.interfaceNumber, 4);
    });

    test(
      'partial Bengle aliases preserve known role metadata in both orders',
      () {
        final fixtures = [
          [
            metadata(
              '/dev/cu.A',
              vid: null,
              pid: 0x000a,
              serial: 'A',
              interfaceNumber: 4,
              productName: 'Bengle',
            ),
            metadata(
              '/dev/tty.A',
              vid: 0x2e8a,
              pid: 0x000a,
              serial: 'A',
              productName: 'Bengle',
            ),
          ],
          [
            metadata(
              '/dev/cu.B',
              vid: 0x2e8a,
              pid: 0x000a,
              serial: 'B',
              productName: null,
            ),
            metadata(
              '/dev/tty.B',
              vid: 0x2e8a,
              pid: 0x000a,
              serial: 'B',
              interfaceNumber: 4,
              productName: 'Bengle',
            ),
          ],
        ];

        for (final fixture in fixtures) {
          for (final batch in [fixture, fixture.reversed.toList()]) {
            final result = dedupeSerialCandidates(batch);
            expect(result, hasLength(1));
            expect(result.single.path, startsWith('/dev/cu.'));
            expect(result.single.productName, 'Bengle');
            expect(result.single.interfaceNumber, 4);
            expect(result.single.canonicalId, startsWith('usb-2e8a-a-'));
          }
        }
      },
    );

    test('conflicting Bengle aliases preserve primary and tap roles', () {
      final cu = metadata(
        '/dev/cu.X',
        vid: null,
        pid: 0x000a,
        serial: 'abc',
        interfaceNumber: 2,
        productName: 'Bengle',
      );
      final tty = metadata(
        '/dev/tty.X',
        vid: 0x2e8a,
        pid: 0x000a,
        serial: 'abc',
        interfaceNumber: 0,
        productName: 'Bengle',
      );

      for (final batch in [
        [cu, tty],
        [tty, cu],
      ]) {
        final result = dedupeSerialCandidates(batch);
        expect(result.map((candidate) => candidate.interfaceNumber).toSet(), {
          0,
          2,
        });
        expect(result.map((candidate) => candidate.path).toSet(), {
          '/dev/cu.X',
          '/dev/tty.X',
        });
      }
    });

    test(
      'conflicting Bengle aliases retain exact owners for every role pair',
      () {
        final fixtures = [
          (
            4,
            0,
            '/dev/cu.X',
            '/dev/tty.X',
            'usb-2e8a-a-abc-if04',
            'usb-2e8a-a-abc',
          ),
          (
            0,
            4,
            '/dev/cu.X',
            '/dev/tty.X',
            'usb-2e8a-a-abc',
            'usb-2e8a-a-abc-if04',
          ),
          (
            2,
            0,
            '/dev/cu.X',
            '/dev/tty.X',
            'usb-2e8a-a-abc-if02',
            'usb-2e8a-a-abc',
          ),
        ];
        for (final fixture in fixtures) {
          final cu = metadata(
            fixture.$3,
            vid: 0x2e8a,
            pid: 0x000a,
            serial: 'abc',
            interfaceNumber: fixture.$1,
            productName: 'Bengle',
          );
          final tty = metadata(
            fixture.$4,
            vid: 0x2e8a,
            pid: 0x000a,
            serial: 'abc',
            interfaceNumber: fixture.$2,
            productName: 'Bengle',
          );
          for (final batch in [
            [cu, tty],
            [tty, cu],
          ]) {
            final result = dedupeSerialCandidates(batch);
            expect(result, hasLength(2));
            final byPath = {
              for (final candidate in result) candidate.path: candidate,
            };
            expect(byPath[fixture.$3]!.canonicalId, fixture.$5);
            expect(byPath[fixture.$4]!.canonicalId, fixture.$6);
            expect(byPath[fixture.$3]!.interfaceNumber, fixture.$1);
            expect(byPath[fixture.$4]!.interfaceNumber, fixture.$2);
          }
        }
      },
    );

    test(
      'partial Bengle aliases preserve tap metadata and strict identity',
      () {
        final cuTap = metadata(
          '/dev/cu.X',
          vid: null,
          pid: 0x000a,
          serial: 'abc',
          interfaceNumber: 2,
          productName: 'Bengle',
        );
        final tty = metadata(
          '/dev/tty.X',
          vid: 0x2e8a,
          pid: 0x1234,
          serial: 'abc',
          productName: 'Bengle',
        );

        final result = dedupeSerialCandidates([cuTap, tty]).single;

        expect(result.interfaceNumber, 2);
        expect(
          isBengleEbusTap(
            vid: result.vid,
            pid: result.pid,
            interfaceNumber: result.interfaceNumber,
            productName: result.productName,
          ),
          isFalse,
        );
      },
    );

    test('trackedSerialIdentities unions tracked ids and alias ids', () {
      expect(
        trackedSerialIdentities(
          trackedIds: {'usb-1-2-abc'},
          trackedPaths: {'/dev/cu.X'},
        ),
        {'usb-1-2-abc', 'serial-cu.X', 'serial-tty.X'},
      );
    });

    test('legacy IDs cover macOS aliases and other port names', () {
      expect(desktopSerialLegacyIds('/dev/cu.wchusbserial535A0000011'), {
        'serial-cu.wchusbserial535A0000011',
        'serial-tty.wchusbserial535A0000011',
      });
      expect(desktopSerialLegacyIds('/dev/ttyUSB0'), {'serial-ttyUSB0'});
    });

    test('acceptedIds includes canonical and legacy IDs', () {
      final candidate = metadata('/dev/cu.X', vid: 1, pid: 2, serial: 'abc');

      expect(candidate.acceptedIds, {
        'usb-1-2-abc',
        'serial-cu.X',
        'serial-tty.X',
      });
    });
  });
}

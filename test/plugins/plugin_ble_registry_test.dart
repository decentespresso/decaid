import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/plugins/plugin_ble_registry.dart';
import 'package:reaprime/src/plugins/plugin_manifest.dart';

PluginDriverDeclaration driver(String id, Map<String, dynamic> match) =>
    PluginDriverDeclaration.fromJson({
      'id': id,
      'type': 'sensor',
      'ble': {'match': match},
    });

void main() {
  test('active binding capacity is bounded by the plugin device quota', () {
    expect(
      PluginBleRegistry().activeBindingLimit,
      PluginBleRegistry.maxActiveBindingLimit,
    );
    expect(() => PluginBleRegistry(activeBindingLimit: 0), throwsArgumentError);
    expect(
      () => PluginBleRegistry(
        activeBindingLimit: PluginBleRegistry.maxActiveBindingLimit + 1,
      ),
      throwsArgumentError,
    );
  });

  test(
    'the active binding quota admits four live bindings and rejects a fifth',
    () {
      final registry = PluginBleRegistry();
      addTearDown(registry.dispose);
      final entry = registry.register(
        pluginId: 'a',
        generation: 1,
        declaration: driver('one', {
          'name': {'exact': 'bookoo'},
        }),
        permissions: {PluginPermissions.transportBle},
        factoryHandle: 'a',
      );
      final claims = [
        for (
          var index = 0;
          index < PluginBleRegistry.maxActiveBindingLimit;
          index++
        )
          registry.reserve(entry, 'binding-$index'),
      ];
      expect(registry.activeBindingCount, 4);
      expect(
        () => registry.reserve(entry, 'binding-4'),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'Active BLE binding limit reached',
          ),
        ),
      );
      expect(registry.activeBindingCount, 4);
      for (final claim in claims) {
        expect(registry.isClaimed(claim.physicalId), isTrue);
      }
      for (final claim in claims) {
        registry.release(claim);
      }
      expect(registry.activeBindingCount, 0);
      expect(registry.reserve(entry, 'binding-4').physicalId, 'binding-4');
    },
  );

  test('a plugin driver never owns a machine advertisement', () {
    final registry = PluginBleRegistry();
    addTearDown(registry.dispose);
    for (final (id, match) in [
      (
        'de1',
        {
          'name': {'prefix': 'DE1'},
        },
      ),
      (
        'bengle',
        {
          'name': {'contains': 'engle'},
        },
      ),
      (
        'nrf',
        {
          'name': {'exact': 'nRF5x'},
        },
      ),
      (
        'advertised',
        {
          'serviceUuids': ['ffff'],
        },
      ),
      (
        'gatt',
        {
          'serviceUuids': ['0000a000-0000-1000-8000-00805f9b34fb'],
        },
      ),
    ]) {
      registry.register(
        pluginId: id,
        generation: 1,
        declaration: driver(id, match),
        permissions: {PluginPermissions.transportBle},
        factoryHandle: id,
      );
    }

    for (final evidence in [
      BleAdvertisementEvidence(name: 'DE1', serviceUuids: const []),
      BleAdvertisementEvidence(name: 'de1plus', serviceUuids: const []),
      BleAdvertisementEvidence(name: 'Bengle', serviceUuids: const []),
      BleAdvertisementEvidence(name: 'nRF5x', serviceUuids: const []),
      BleAdvertisementEvidence(name: 'Coffee', serviceUuids: const ['FFFF']),
      BleAdvertisementEvidence(name: 'Coffee', serviceUuids: const ['a000']),
      BleAdvertisementEvidence(
        name: 'DE1',
        nameComplete: false,
        servicesComplete: false,
        source: BleEvidenceSource.system,
      ),
    ]) {
      final decision = registry.decide(evidence);
      expect(
        decision.kind,
        PluginBleOwnership.native,
        reason: '${evidence.name} ${evidence.serviceUuids}',
      );
      expect(decision.drivers, isEmpty);
    }
    expect(
      registry
          .decide(
            BleAdvertisementEvidence(name: 'Gengle', serviceUuids: const []),
          )
          .drivers
          .single
          .pluginId,
      'bengle',
    );
  });

  test('shared FFFF is not itself machine evidence', () {
    expect(
      PluginBleRegistry.isMachineAdvertisement(
        BleAdvertisementEvidence(
          name: 'BOOKOO MT80 9fccd820',
          serviceUuids: const ['ffff'],
        ),
      ),
      isFalse,
      reason: 'PLUGIN_FFFF_NOT_MACHINE_EVIDENCE',
    );
    expect(
      PluginBleRegistry.isMachineAdvertisement(
        BleAdvertisementEvidence(
          name: 'Coffee',
          serviceUuids: const ['0000FFFF-0000-1000-8000-00805F9B34FB'],
        ),
      ),
      isFalse,
      reason: 'PLUGIN_FFFF_NOT_MACHINE_EVIDENCE',
    );
    for (final evidence in [
      BleAdvertisementEvidence(name: 'DE1', serviceUuids: const ['ffff']),
      BleAdvertisementEvidence(name: 'nRF5x', serviceUuids: const ['ffff']),
      BleAdvertisementEvidence(name: 'Bengle', serviceUuids: const ['ffff']),
      BleAdvertisementEvidence(name: 'Coffee', serviceUuids: const ['a000']),
      BleAdvertisementEvidence(
        name: 'Coffee',
        serviceUuids: const ['0000A000-0000-1000-8000-00805F9B34FB'],
      ),
    ]) {
      expect(
        PluginBleRegistry.isMachineAdvertisement(evidence),
        isTrue,
        reason: 'PLUGIN_MACHINE_EVIDENCE_NATIVE ${evidence.name}',
      );
    }
  });

  test('shared FFFF plugin eligibility requires a matching name predicate', () {
    final registry = PluginBleRegistry();
    addTearDown(registry.dispose);
    registry.register(
      pluginId: 'mt80',
      generation: 1,
      declaration: driver('grinder', {
        'name': {'contains': 'MT80'},
      }),
      permissions: {PluginPermissions.transportBle},
      factoryHandle: 'mt80',
    );
    registry.register(
      pluginId: 'uuid-only',
      generation: 1,
      declaration: driver('scale', {
        'serviceUuids': ['ffff'],
      }),
      permissions: {PluginPermissions.transportBle},
      factoryHandle: 'uuid-only',
    );
    for (final services in [
      const ['ffff'],
      const ['FFFF'],
      const ['0000ffff'],
      const ['0000ffff-0000-1000-8000-00805f9b34fb'],
      const ['0000FFFF-0000-1000-8000-00805F9B34FB'],
    ]) {
      final decision = registry.decide(
        BleAdvertisementEvidence(
          name: 'BOOKOO MT80 9fccd820',
          serviceUuids: services,
        ),
      );
      expect(
        decision.kind,
        PluginBleOwnership.plugin,
        reason: 'PLUGIN_FFFF_NAME_ELIGIBILITY $services',
      );
      expect(decision.drivers.single.pluginId, 'mt80');
    }
    expect(
      registry
          .decide(
            BleAdvertisementEvidence(
              name: 'BOOKOO MT80 9fccd820',
              serviceUuids: const [],
            ),
          )
          .kind,
      PluginBleOwnership.plugin,
      reason: 'PLUGIN_DISCOVERY_WITHOUT_ADVERTISED_SERVICES',
    );
    final denied = registry.decide(
      BleAdvertisementEvidence(name: 'Coffee', serviceUuids: const ['FFFF']),
    );
    expect(
      denied.kind,
      PluginBleOwnership.native,
      reason: 'PLUGIN_FFFF_UUID_ONLY_DENIED',
    );
    expect(denied.drivers, isEmpty);
    for (final evidence in [
      BleAdvertisementEvidence(name: 'DE1', serviceUuids: const ['ffff']),
      BleAdvertisementEvidence(name: 'de1plus', serviceUuids: const ['ffff']),
      BleAdvertisementEvidence(name: 'Bengle', serviceUuids: const ['ffff']),
      BleAdvertisementEvidence(name: 'nRF5x', serviceUuids: const ['ffff']),
      BleAdvertisementEvidence(name: 'MT80', serviceUuids: const ['a000']),
      BleAdvertisementEvidence(
        name: 'MT80',
        serviceUuids: const ['0000A000-0000-1000-8000-00805F9B34FB'],
      ),
    ]) {
      final decision = registry.decide(evidence);
      expect(
        decision.kind,
        PluginBleOwnership.native,
        reason: 'PLUGIN_MACHINE_EVIDENCE_NATIVE ${evidence.name}',
      );
      expect(decision.drivers, isEmpty);
    }
  });

  test('shared FFFF keeps conflict handling among name-matched plugins', () {
    final registry = PluginBleRegistry();
    addTearDown(registry.dispose);
    for (final (id, value) in [('a', 'MT80'), ('b', 'BOOKOO')]) {
      registry.register(
        pluginId: id,
        generation: 1,
        declaration: driver('grinder-$id', {
          'name': {'contains': value},
        }),
        permissions: {PluginPermissions.transportBle},
        factoryHandle: id,
      );
    }
    final decision = registry.decide(
      BleAdvertisementEvidence(
        name: 'BOOKOO MT80 9fccd820',
        serviceUuids: const ['ffff'],
      ),
    );
    expect(
      decision.kind,
      PluginBleOwnership.conflict,
      reason: 'PLUGIN_FFFF_CONFLICT_PRESERVED',
    );
    expect(decision.drivers, hasLength(2));
  });

  test('name completeness reaches ownership decisions', () {
    final registry = PluginBleRegistry();
    addTearDown(registry.dispose);
    registry.register(
      pluginId: 'a',
      generation: 1,
      declaration: driver('one', {
        'name': {'exact': 'bookoo'},
      }),
      permissions: {PluginPermissions.transportBle},
      factoryHandle: 'a',
    );
    expect(
      registry.decide(BleAdvertisementEvidence(nameComplete: true)).kind,
      PluginBleOwnership.native,
    );
    expect(
      registry.decide(BleAdvertisementEvidence(nameComplete: false)).kind,
      PluginBleOwnership.pending,
    );
    expect(
      registry.decide(BleAdvertisementEvidence()).kind,
      PluginBleOwnership.native,
    );
    expect(
      registry
          .decide(BleAdvertisementEvidence(source: BleEvidenceSource.system))
          .kind,
      PluginBleOwnership.pending,
    );
  });

  test('equally complete observations use freshness across sources', () {
    for (final complete in [false, true]) {
      final older = BleAdvertisementEvidence(
        name: 'old',
        nameComplete: complete,
        serviceUuids: [],
        servicesComplete: complete,
        observedAt: DateTime.utc(2026, 9, 8),
      );
      final newer = BleAdvertisementEvidence(
        name: 'new',
        nameComplete: complete,
        serviceUuids: [],
        servicesComplete: complete,
        source: BleEvidenceSource.system,
        observedAt: DateTime.utc(2026, 9, 8, 0, 0, 1),
      );
      for (final observations in [
        [older, newer],
        [newer, older],
      ]) {
        final cache = BleAdvertisementCache()..beginGeneration(1);
        for (final observation in observations) {
          cache.record('one', 1, observation);
        }
        expect(cache.get('one'), same(newer));
      }
    }
  });

  test('complete absence cannot be erased by newer unavailable metadata', () {
    final absent = BleAdvertisementEvidence(
      nameComplete: true,
      serviceUuids: [],
      servicesComplete: true,
      source: BleEvidenceSource.system,
      observedAt: DateTime.utc(2026, 9, 8),
    );
    final unavailable = BleAdvertisementEvidence(
      nameComplete: false,
      serviceUuids: [],
      servicesComplete: true,
      observedAt: DateTime.utc(2026, 9, 8, 0, 0, 1),
    );
    for (final observations in [
      [absent, unavailable],
      [unavailable, absent],
    ]) {
      final cache = BleAdvertisementCache()..beginGeneration(1);
      for (final observation in observations) {
        cache.record('one', 1, observation);
      }
      expect(cache.get('one'), same(absent));
    }
  });

  test(
    'complete system evidence defeats incomplete advertisement in either order',
    () {
      final registry = PluginBleRegistry();
      addTearDown(registry.dispose);
      registry.register(
        pluginId: 'a',
        generation: 1,
        declaration: driver('one', {
          'name': {'exact': 'bookoo'},
          'serviceUuids': ['0ffe'],
        }),
        permissions: {PluginPermissions.transportBle},
        factoryHandle: 'a',
      );
      final advertisement = BleAdvertisementEvidence(
        name: 'bookoo',
        serviceUuids: [],
        servicesComplete: false,
        observedAt: DateTime.utc(2026, 9, 8),
      );
      final system = BleAdvertisementEvidence(
        name: 'bookoo',
        nameComplete: true,
        serviceUuids: ['0ffe'],
        servicesComplete: true,
        source: BleEvidenceSource.system,
        observedAt: DateTime.utc(2026, 9, 8, 0, 0, 1),
      );
      for (final observations in [
        [advertisement, system],
        [system, advertisement],
      ]) {
        final cache = BleAdvertisementCache()..beginGeneration(1);
        for (final observation in observations) {
          cache.record('one', 1, observation);
        }
        expect(cache.get('one'), same(system));
        expect(
          registry.decide(cache.get('one')!).kind,
          PluginBleOwnership.plugin,
        );
      }
    },
  );

  test(
    'an empty system service list does not prove a negative advertisement',
    () {
      final registry = PluginBleRegistry();
      registry.register(
        pluginId: 'a',
        generation: 1,
        declaration: driver('one', {
          'serviceUuids': ['0ffe'],
        }),
        permissions: {PluginPermissions.transportBle},
        factoryHandle: 'a',
      );
      expect(
        registry
            .decide(
              BleAdvertisementEvidence(
                source: BleEvidenceSource.system,
                serviceUuids: [],
              ),
            )
            .kind,
        PluginBleOwnership.pending,
      );
    },
  );

  test('a declaration without a permitted runtime factory is ineligible', () {
    final registry = PluginBleRegistry();
    final declaration = driver('one', {
      'name': {'exact': 'bookoo'},
    });
    expect(
      () => registry.register(
        pluginId: 'a',
        generation: 1,
        declaration: declaration,
        permissions: {},
        factoryHandle: 'factory',
      ),
      throwsStateError,
    );
    expect(
      registry.decide(BleAdvertisementEvidence(name: 'bookoo')).kind,
      PluginBleOwnership.native,
    );
  });

  test('definite match cannot defeat an indeterminate competitor', () {
    final registry = PluginBleRegistry();
    registry.register(
      pluginId: 'a',
      generation: 1,
      declaration: driver('one', {
        'name': {'exact': 'bookoo'},
      }),
      permissions: {PluginPermissions.transportBle},
      factoryHandle: 'a',
    );
    registry.register(
      pluginId: 'b',
      generation: 2,
      declaration: driver('two', {
        'serviceUuids': ['0ffe'],
      }),
      permissions: {PluginPermissions.transportBle},
      factoryHandle: 'b',
    );
    expect(
      registry.decide(BleAdvertisementEvidence(name: 'bookoo')).kind,
      PluginBleOwnership.pending,
    );
    final conflict = registry.decide(
      BleAdvertisementEvidence(name: 'bookoo', serviceUuids: ['0ffe']),
    );
    expect(conflict.kind, PluginBleOwnership.conflict);
    expect(conflict.drivers.map((driver) => driver.pluginId), ['a', 'b']);
    final owned = registry.decide(
      BleAdvertisementEvidence(name: 'bookoo', serviceUuids: []),
    );
    expect(owned.kind, PluginBleOwnership.plugin);
    expect(owned.drivers.single.pluginId, 'a');
    registry.removeGeneration('a', 1);
    expect(
      registry
          .decide(BleAdvertisementEvidence(name: 'bookoo', serviceUuids: []))
          .kind,
      PluginBleOwnership.native,
    );
  });

  test('complete advertisement supersedes incomplete system metadata in either order', () {
    final advertisement = BleAdvertisementEvidence(
      name: 'bookoo',
      serviceUuids: ['0ffe'],
      observedAt: DateTime.utc(2026, 9, 7),
    );
    final system = BleAdvertisementEvidence(
      name: 'bookoo',
      source: BleEvidenceSource.system,
      observedAt: DateTime.utc(2026, 9, 7, 0, 0, 1),
    );
    for (final observations in [
      [system, advertisement],
      [advertisement, system],
    ]) {
      final cache = BleAdvertisementCache();
      cache.beginGeneration(1);
      for (final observation in observations) {
        cache.record('AB:CD', 1, observation);
      }
      expect(cache.get('ab:cd')!.serviceUuids, ['0ffe']);
      expect(cache.get('ab:cd')!.source, BleEvidenceSource.advertisement);
      cache.beginGeneration(2);
      expect(cache.get('ab:cd'), isNull);
      cache.record('AB:CD', 1, advertisement);
      expect(cache.get('ab:cd'), isNull);
    }
  });

  test('observations are not combined into a fabricated match', () {
    final cache = BleAdvertisementCache()..beginGeneration(1);
    cache.record('one', 1, BleAdvertisementEvidence(name: 'bookoo'));
    cache.record('one', 1, BleAdvertisementEvidence(serviceUuids: ['0ffe']));
    expect(cache.get('one')!.name, isNull);
  });

  test(
    'stale factory and physical claims cannot pass connection admission',
    () {
      final registry = PluginBleRegistry(activeBindingLimit: 2);
      final entry = registry.register(
        pluginId: 'a',
        generation: 1,
        declaration: driver('one', {
          'name': {'exact': 'bookoo'},
        }),
        permissions: {PluginPermissions.transportBle},
        factoryHandle: 'a',
      );
      final first = registry.reserve(entry, 'AB:CD');
      expect(first.publicId, 'plugin:a:one:ab:cd');
      expect(() => registry.reserve(entry, 'ab:cd'), throwsStateError);
      final second = registry.reserve(entry, 'other');
      expect(() => registry.reserve(entry, 'third'), throwsStateError);
      registry.removeGeneration('a', 1);
      expect(() => registry.reserve(entry, 'third'), throwsStateError);
      expect(registry.activeBindingCount, 2);
      registry.release(first);
      registry.release(first);
      expect(registry.activeBindingCount, 1);
      registry.release(second);
      expect(registry.activeBindingCount, 0);
    },
  );
}

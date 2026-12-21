import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/services/account/account_consent_store.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart'
    show CredentialStore;

class _StorageFailure implements Exception {
  @override
  String toString() => 'credential store unavailable';
}

class _GatedCredentialStore implements CredentialStore {
  final Map<String, String> values = {};
  final List<String> operations = [];

  Completer<void>? _readGate;
  Completer<void>? _writeGate;
  Completer<void>? _deleteGate;

  Object? deleteError;
  bool deleteLeavesValue = false;
  bool deleteLeavesEmptyValue = false;
  int readsToFail = 0;

  void holdReads() => _readGate = Completer<void>();
  void holdWrites() => _writeGate = Completer<void>();
  void holdDeletes() => _deleteGate = Completer<void>();

  void releaseReads() {
    final gate = _readGate;
    _readGate = null;
    gate?.complete();
  }

  void releaseWrites() {
    final gate = _writeGate;
    _writeGate = null;
    gate?.complete();
  }

  void releaseDeletes() {
    final gate = _deleteGate;
    _deleteGate = null;
    gate?.complete();
  }

  @override
  Future<String?> read({required String key}) async {
    operations.add('read:$key');
    if (readsToFail > 0) {
      readsToFail--;
      throw _StorageFailure();
    }
    final gate = _readGate;
    if (gate != null) await gate.future;
    return values[key];
  }

  @override
  Future<void> write({required String key, required String value}) async {
    operations.add('write:$key');
    final gate = _writeGate;
    if (gate != null) await gate.future;
    values[key] = value;
  }

  @override
  Future<void> delete({required String key}) async {
    operations.add('delete:$key');
    final gate = _deleteGate;
    if (gate != null) await gate.future;
    final error = deleteError;
    if (error != null) throw error;
    if (deleteLeavesValue) return;
    if (deleteLeavesEmptyValue) {
      values[key] = '';
      return;
    }
    values.remove(key);
  }
}

const _consentKey = 'account_proxy_consent';

void main() {
  late _GatedCredentialStore credentials;
  late AccountConsentStore store;

  setUp(() {
    credentials = _GatedCredentialStore();
    store = AccountConsentStore(credentialStore: credentials);
  });

  test('returns no decision for an unknown caller', () async {
    expect(await store.read('skin:aileen'), isNull);
  });

  test('allowed and denied decisions survive store recreation', () async {
    await store.write('skin:aileen', AccountConsentDecision.allowed);
    await store.write('api:laptop', AccountConsentDecision.denied);

    final reloaded = AccountConsentStore(credentialStore: credentials);
    expect(await reloaded.read('skin:aileen'), AccountConsentDecision.allowed);
    expect(await reloaded.read('api:laptop'), AccountConsentDecision.denied);
  });

  test('malformed persisted data fails closed', () async {
    credentials.values['account_proxy_consent'] = '{broken';

    expect(await store.read('skin:aileen'), isNull);
  });

  group('reset', () {
    test('removes allowed and denied decisions and the stored key', () async {
      await store.write('skin:aileen', AccountConsentDecision.allowed);
      await store.write(
        'plugin:dye2.reaplugin',
        AccountConsentDecision.allowed,
      );
      await store.write('api:laptop', AccountConsentDecision.denied);
      expect(credentials.values.containsKey(_consentKey), isTrue);

      await store.reset();

      expect(
        credentials.values.containsKey(_consentKey),
        isFalse,
        reason: 'the whole decision map must be deleted, not rewritten empty',
      );
      expect(credentials.operations.where((op) => op.startsWith('delete')), [
        'delete:$_consentKey',
      ]);
    });

    test('invalidates the cached decisions of the same instance', () async {
      await store.write('skin:aileen', AccountConsentDecision.allowed);
      await store.write('api:laptop', AccountConsentDecision.denied);

      await store.reset();

      expect(await store.read('skin:aileen'), isNull);
      expect(await store.read('api:laptop'), isNull);
    });

    test('a store created afterwards reads no decision', () async {
      await store.write('skin:aileen', AccountConsentDecision.allowed);
      await store.reset();

      final fresh = AccountConsentStore(credentialStore: credentials);
      expect(await fresh.read('skin:aileen'), isNull);
      expect(await fresh.read('api:laptop'), isNull);
    });

    test('leaves unrelated credential entries untouched', () async {
      credentials.values.addAll({
        'email': 'factory@example.com',
        'password': 'factory-password',
        'github_pat': 'pat-canary',
        'proxy_tokens': '{"token":"canary"}',
      });
      await store.write('skin:aileen', AccountConsentDecision.allowed);

      await store.reset();

      expect(credentials.values, {
        'email': 'factory@example.com',
        'password': 'factory-password',
        'github_pat': 'pat-canary',
        'proxy_tokens': '{"token":"canary"}',
      });
      expect(
        credentials.operations.where((op) => op.startsWith('delete')).toList(),
        ['delete:$_consentKey'],
      );
    });

    test('is serialized behind an in-flight load', () async {
      credentials.values[_consentKey] = '{"skin:aileen":"allowed"}';
      credentials.holdReads();

      final inFlightLoad = store.read('skin:aileen');
      await pumpEventQueue();
      expect(credentials.operations, ['read:$_consentKey']);

      final reset = store.reset();
      await pumpEventQueue();
      expect(credentials.operations, [
        'read:$_consentKey',
      ], reason: 'reset must wait for the load it deletes behind');

      credentials.releaseReads();
      expect(await inFlightLoad, AccountConsentDecision.allowed);
      await reset;

      expect(credentials.values.containsKey(_consentKey), isFalse);
      expect(credentials.operations, [
        'read:$_consentKey',
        'delete:$_consentKey',
        'read:$_consentKey',
      ]);
      expect(await store.read('skin:aileen'), isNull);
    });

    test('is serialized behind an in-flight write and still wins', () async {
      credentials.holdWrites();
      final inFlightWrite = store.write(
        'skin:aileen',
        AccountConsentDecision.allowed,
      );
      await pumpEventQueue();

      final reset = store.reset();
      await pumpEventQueue();
      expect(
        credentials.operations.where((op) => op.startsWith('delete')),
        isEmpty,
        reason: 'the delete must queue behind the write it supersedes',
      );

      credentials.releaseWrites();
      await inFlightWrite;
      await reset;

      expect(credentials.values.containsKey(_consentKey), isFalse);
      expect(await store.read('skin:aileen'), isNull);
    });

    test('closes the fence when the reset is requested', () async {
      final captured = store.resetGeneration;
      credentials.holdWrites();

      final inFlightWrite = store.writeIfCurrent(
        'api:laptop',
        AccountConsentDecision.allowed,
        resetGeneration: captured,
      );
      await pumpEventQueue();
      expect(credentials.operations, [
        'read:$_consentKey',
        'write:$_consentKey',
      ]);

      final reset = store.reset();
      expect(
        store.resetGeneration,
        1,
        reason:
            'the fence must close when the reset is requested, not when '
            'its queued delete starts',
      );
      await pumpEventQueue();
      expect(
        credentials.operations.where((op) => op.startsWith('delete')),
        isEmpty,
        reason: 'the delete is still queued behind the held write',
      );

      credentials.releaseWrites();
      expect(
        await inFlightWrite,
        isFalse,
        reason:
            'a decision that stopped being current while its write was '
            'awaited must not report success',
      );
      await reset;

      expect(credentials.values.containsKey(_consentKey), isFalse);
      expect(await store.read('api:laptop'), isNull);
    });

    test('reports a readback failure and a retry removes the key', () async {
      await store.write('skin:aileen', AccountConsentDecision.allowed);

      credentials.readsToFail = 1;
      await expectLater(store.reset(), throwsA(isA<_StorageFailure>()));

      expect(
        credentials.values.containsKey(_consentKey),
        isFalse,
        reason: 'the delete ran before the readback that verified it',
      );
      expect(
        await store.read('skin:aileen'),
        isNull,
        reason: 'an unverified reset must not restore a decision from cache',
      );

      await store.reset();

      expect(credentials.values.containsKey(_consentKey), isFalse);
      expect(
        await AccountConsentStore(credentialStore: credentials)
            .read('skin:aileen'),
        isNull,
      );
    });

    test('rejects a delete that leaves an empty value behind', () async {
      await store.write('skin:aileen', AccountConsentDecision.allowed);
      credentials.deleteLeavesEmptyValue = true;

      await expectLater(store.reset(), throwsA(isA<StateError>()));
      expect(
        credentials.values.containsKey(_consentKey),
        isTrue,
        reason: 'an empty value is not a deletion',
      );

      credentials.deleteLeavesEmptyValue = false;
      await store.reset();

      expect(credentials.values.containsKey(_consentKey), isFalse);
    });

    test('reports a delete failure and a retry removes the key', () async {
      await store.write('skin:aileen', AccountConsentDecision.allowed);
      credentials.deleteError = _StorageFailure();

      await expectLater(store.reset(), throwsA(isA<_StorageFailure>()));

      expect(
        credentials.values.containsKey(_consentKey),
        isTrue,
        reason: 'a failed reset must not claim the decisions were removed',
      );
      expect(
        await store.read('skin:aileen'),
        AccountConsentDecision.allowed,
        reason: 'no false success: the durable decision is still observable',
      );

      credentials.deleteError = null;
      await store.reset();

      expect(credentials.values.containsKey(_consentKey), isFalse);
      expect(await store.read('skin:aileen'), isNull);
      expect(
        await AccountConsentStore(credentialStore: credentials)
            .read('skin:aileen'),
        isNull,
      );
    });

    test(
      'rejects a delete that reports success but leaves the value',
      () async {
        await store.write('skin:aileen', AccountConsentDecision.allowed);
        credentials.deleteLeavesValue = true;

        await expectLater(store.reset(), throwsA(isA<StateError>()));

        expect(credentials.values.containsKey(_consentKey), isTrue);
        expect(await store.read('skin:aileen'), AccountConsentDecision.allowed);
      },
    );

    test('advances the reset generation once per reset', () async {
      expect(store.resetGeneration, 0);

      await store.reset();
      expect(store.resetGeneration, 1);

      credentials.deleteError = _StorageFailure();
      await expectLater(store.reset(), throwsA(isA<_StorageFailure>()));
      expect(
        store.resetGeneration,
        2,
        reason: 'a failed reset still fences the decisions it tried to remove',
      );
    });

    test('refuses a decision captured before a reset', () async {
      final captured = store.resetGeneration;
      await store.write('api:laptop', AccountConsentDecision.denied);

      await store.reset();

      expect(
        await store.writeIfCurrent(
          'api:laptop',
          AccountConsentDecision.allowed,
          resetGeneration: captured,
        ),
        isFalse,
      );
      expect(credentials.values.containsKey(_consentKey), isFalse);
      expect(await store.read('api:laptop'), isNull);
    });

    test('persists a decision captured after a reset', () async {
      await store.reset();

      expect(
        await store.writeIfCurrent(
          'api:laptop',
          AccountConsentDecision.allowed,
          resetGeneration: store.resetGeneration,
        ),
        isTrue,
      );
      expect(await store.read('api:laptop'), AccountConsentDecision.allowed);
      expect(
        await AccountConsentStore(credentialStore: credentials)
            .read('api:laptop'),
        AccountConsentDecision.allowed,
      );
    });
  });
}

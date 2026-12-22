import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/services/account/account_consent_store.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart'
    show CredentialStore;
import 'package:reaprime/src/services/account/shot_publication_grant_store.dart';

import 'decent_proxy_service_test.dart' show FakeCredentialStore;

class _FailingCredentialStore implements CredentialStore {
  final _inner = FakeCredentialStore();
  String? failingWriteKey;
  int? remainingWriteFailures;
  String? droppingWriteKey;
  int? remainingDroppedWrites;
  String? failingDeleteKey;
  int? remainingDeleteFailures;
  String? droppingDeleteKey;
  int? remainingDroppedDeletes;
  String? failingReadKey;
  int? remainingReadFailures;

  @override
  Future<String?> read({required String key}) async {
    if (key == failingReadKey && (remainingReadFailures ?? 0) > 0) {
      remainingReadFailures = remainingReadFailures! - 1;
      throw StateError('read failed');
    }
    return _inner.read(key: key);
  }

  @override
  Future<void> write({required String key, required String value}) async {
    if (key == failingWriteKey && (remainingWriteFailures ?? 0) > 0) {
      remainingWriteFailures = remainingWriteFailures! - 1;
      throw StateError('write failed');
    }
    if (key == droppingWriteKey && (remainingDroppedWrites ?? 0) > 0) {
      remainingDroppedWrites = remainingDroppedWrites! - 1;
      return;
    }
    await _inner.write(key: key, value: value);
  }

  @override
  Future<void> delete({required String key}) async {
    if (key == failingDeleteKey && (remainingDeleteFailures ?? 0) > 0) {
      remainingDeleteFailures = remainingDeleteFailures! - 1;
      throw StateError('delete failed');
    }
    if (key == droppingDeleteKey && (remainingDroppedDeletes ?? 0) > 0) {
      remainingDroppedDeletes = remainingDroppedDeletes! - 1;
      return;
    }
    await _inner.delete(key: key);
  }
}

class _GatedCredentialStore extends _FailingCredentialStore {
  Completer<void>? readGate;
  Completer<void>? writeGate;
  final readStarted = Completer<void>();
  final writeStarted = Completer<void>();

  @override
  Future<String?> read({required String key}) async {
    if (key == ShotPublicationGrantStore.storageKey && readGate != null) {
      final gate = readGate!;
      readGate = null;
      if (!readStarted.isCompleted) readStarted.complete();
      await gate.future;
    }
    return super.read(key: key);
  }

  @override
  Future<void> write({required String key, required String value}) async {
    if (key == ShotPublicationGrantStore.storageKey && writeGate != null) {
      final gate = writeGate!;
      writeGate = null;
      if (!writeStarted.isCompleted) writeStarted.complete();
      await gate.future;
    }
    await super.write(key: key, value: value);
  }
}

void main() {
  late _FailingCredentialStore credentials;
  late ShotPublicationGrantStore store;

  setUp(() {
    credentials = _FailingCredentialStore();
    store = ShotPublicationGrantStore(credentialStore: credentials);
  });

  test('an upgrade with remembered account consent has no grants', () async {
    await credentials.write(
      key: 'account_proxy_consent',
      value: jsonEncode({'skin:streamline': 'allowed', 'api:x': 'allowed'}),
    );

    expect(await store.has('skin:streamline', 'install-a', 'acct-1'), isFalse);
    expect(await store.list('acct-1'), isEmpty);
  });

  test(
    'a grant persisted without an installation identity is dropped',
    () async {
      await credentials.write(
        key: ShotPublicationGrantStore.storageKey,
        value: jsonEncode([
          {
            'skin': 'skin:streamline',
            'label': 'Streamline',
            'account': 'acct-1',
          },
        ]),
      );

      final reloaded = ShotPublicationGrantStore(credentialStore: credentials);
      expect(
        await reloaded.has('skin:streamline', 'install-a', 'acct-1'),
        isFalse,
      );
      expect(await reloaded.list('acct-1'), isEmpty);
    },
  );

  test('a grant applies only to its skin, installation and account', () async {
    await store.grant(
      skinKey: 'skin:a',
      skinLabel: 'A',
      accountId: 'acct-1',
      installationId: 'install-a',
    );

    expect(await store.has('skin:a', 'install-a', 'acct-1'), isTrue);
    expect(await store.has('skin:a', 'install-b', 'acct-1'), isFalse);
    expect(await store.has('skin:b', 'install-a', 'acct-1'), isFalse);
    expect(await store.has('skin:a', 'install-a', 'acct-2'), isFalse);
  });

  test(
    'grants persist across store instances with their installation',
    () async {
      await store.grant(
        skinKey: 'skin:a',
        skinLabel: 'A',
        accountId: 'acct-1',
        installationId: 'install-a',
      );

      final reloaded = ShotPublicationGrantStore(credentialStore: credentials);
      expect(await reloaded.has('skin:a', 'install-a', 'acct-1'), isTrue);
      expect((await reloaded.list('acct-1')).single.skinLabel, 'A');
      expect(
        (await reloaded.list('acct-1')).single.installationId,
        'install-a',
      );
    },
  );

  test(
    'a new installation of the same skin does not inherit the grant',
    () async {
      await store.grant(
        skinKey: 'skin:streamline',
        skinLabel: 'Streamline',
        accountId: 'acct-1',
        installationId: 'install-a',
      );

      expect(await store.has('skin:streamline', 'install-a', 'acct-1'), isTrue);
      expect(
        await store.has('skin:streamline', 'install-b', 'acct-1'),
        isFalse,
      );
    },
  );

  test('failed revoke disables the grant until a retry succeeds', () async {
    final failing = credentials;
    await store.grant(
      skinKey: 'skin:a',
      skinLabel: 'A',
      accountId: 'acct-1',
      installationId: 'install-a',
    );
    failing.failingWriteKey = ShotPublicationGrantStore.storageKey;
    failing.remainingWriteFailures = 1;

    await expectLater(
      store.revoke('skin:a', 'acct-1'),
      throwsA(isA<StateError>()),
    );

    expect(store.hasCached('skin:a', 'install-a', 'acct-1'), isFalse);
    expect(await store.has('skin:a', 'install-a', 'acct-1'), isFalse);
    expect((await store.list('acct-1')).single.skinLabel, 'A');
    expect(store.persistenceError, isNotNull);

    await store.retryRevoke('skin:a', 'acct-1');
    expect(await store.has('skin:a', 'install-a', 'acct-1'), isFalse);
    expect(
      await ShotPublicationGrantStore(credentialStore: credentials)
          .list('acct-1'),
      isEmpty,
    );
  });

  test(
    'a successful second revoke does not clear the first persistence warning',
    () async {
      await store.grant(
        skinKey: 'skin:first',
        skinLabel: 'First',
        accountId: 'acct-1',
        installationId: 'install-first',
      );
      await store.grant(
        skinKey: 'skin:second',
        skinLabel: 'Second',
        accountId: 'acct-1',
        installationId: 'install-second',
      );
      credentials.failingWriteKey = ShotPublicationGrantStore.storageKey;
      credentials.remainingWriteFailures = 1;

      await expectLater(
        store.revoke('skin:first', 'acct-1'),
        throwsA(isA<StateError>()),
      );
      await store.revoke('skin:second', 'acct-1');

      expect(store.persistenceError, isNotNull);
      expect(
        (await ShotPublicationGrantStore(credentialStore: credentials)
                .list('acct-1'))
            .map((grant) => grant.skinKey),
        ['skin:first'],
      );

      await store.retryRevoke('skin:first', 'acct-1');
      expect(
        await ShotPublicationGrantStore(credentialStore: credentials)
            .list('acct-1'),
        isEmpty,
      );
      expect(store.persistenceError, isNull);
    },
  );

  test('revoking a grant keeps account read consent', () async {
    final consent = AccountConsentStore(credentialStore: credentials);
    await consent.write('skin:a', AccountConsentDecision.allowed);
    await store.grant(
      skinKey: 'skin:a',
      skinLabel: 'A',
      accountId: 'acct-1',
      installationId: 'install-a',
    );
    final generation = store.generation;

    await store.revoke('skin:a', 'acct-1');

    expect(await store.has('skin:a', 'install-a', 'acct-1'), isFalse);
    expect(store.generation, greaterThan(generation));
    expect(
      await AccountConsentStore(credentialStore: credentials).read('skin:a'),
      AccountConsentDecision.allowed,
    );
  });

  test(
    'clear removes every grant and bumps the generation synchronously',
    () async {
      await store.grant(
        skinKey: 'skin:a',
        skinLabel: 'A',
        accountId: 'acct-1',
        installationId: 'install-a',
      );
      await store.grant(
        skinKey: 'skin:b',
        skinLabel: 'B',
        accountId: 'acct-2',
        installationId: 'install-b',
      );
      final generation = store.generation;

      final clearing = store.clear();
      expect(store.generation, greaterThan(generation));
      expect((await clearing).confirmed, isTrue);

      expect(await store.has('skin:a', 'install-a', 'acct-1'), isFalse);
      expect(await store.has('skin:b', 'install-b', 'acct-2'), isFalse);
      expect(
        await credentials.read(key: ShotPublicationGrantStore.storageKey),
        isNull,
      );
    },
  );

  test(
    'a silently ignored delete still leaves a confirmed empty record',
    () async {
      await store.grant(
        skinKey: 'skin:a',
        skinLabel: 'A',
        accountId: 'acct-1',
        installationId: 'install-a',
      );
      credentials.droppingDeleteKey = ShotPublicationGrantStore.storageKey;
      credentials.remainingDroppedDeletes = 10;

      expect((await store.clear()).confirmed, isTrue);

      expect(
        await credentials.read(key: ShotPublicationGrantStore.storageKey),
        '[]',
      );
      expect(
        await ShotPublicationGrantStore(credentialStore: credentials)
            .list('acct-1'),
        isEmpty,
      );
    },
  );

  test(
    'failed deletion during clear overwrites the record with an empty list',
    () async {
      await store.grant(
        skinKey: 'skin:a',
        skinLabel: 'A',
        accountId: 'acct-1',
        installationId: 'install-a',
      );
      credentials.failingDeleteKey = ShotPublicationGrantStore.storageKey;
      credentials.remainingDeleteFailures = 10;

      expect((await store.clear()).confirmed, isTrue);

      expect(
        await credentials.read(key: ShotPublicationGrantStore.storageKey),
        '[]',
      );
      expect(
        await ShotPublicationGrantStore(credentialStore: credentials)
            .list('acct-1'),
        isEmpty,
      );
    },
  );

  test(
    'clear reports failed persistence when deletion and overwrite both throw',
    () async {
      await store.grant(
        skinKey: 'skin:a',
        skinLabel: 'A',
        accountId: 'acct-1',
        installationId: 'install-a',
      );
      credentials.failingDeleteKey = ShotPublicationGrantStore.storageKey;
      credentials.remainingDeleteFailures = 10;
      credentials.failingWriteKey = ShotPublicationGrantStore.storageKey;
      credentials.remainingWriteFailures = 10;

      final result = await store.clear();

      expect(result.confirmed, isFalse);
      expect(result.affectedUnknown, isFalse);
      expect(result.affected.single.skinKey, 'skin:a');
      expect(result.affected.single.installationId, 'install-a');
      expect(store.hasCached('skin:a', 'install-a', 'acct-1'), isFalse);
      expect(await store.has('skin:a', 'install-a', 'acct-1'), isFalse);
      expect(
        await credentials.read(key: ShotPublicationGrantStore.storageKey),
        contains('acct-1'),
      );
    },
  );

  test('clear reports failed persistence when the empty overwrite cannot be '
      'read back', () async {
    await store.grant(
      skinKey: 'skin:a',
      skinLabel: 'A',
      accountId: 'acct-1',
      installationId: 'install-a',
    );
    credentials.failingDeleteKey = ShotPublicationGrantStore.storageKey;
    credentials.remainingDeleteFailures = 10;
    credentials.droppingWriteKey = ShotPublicationGrantStore.storageKey;
    credentials.remainingDroppedWrites = 10;

    final result = await store.clear();

    expect(result.confirmed, isFalse);
    expect(result.affectedUnknown, isFalse);
    expect(result.affected.single.installationId, 'install-a');
    expect(store.hasCached('skin:a', 'install-a', 'acct-1'), isFalse);
    expect(await store.has('skin:a', 'install-a', 'acct-1'), isFalse);
    expect(
      await credentials.read(key: ShotPublicationGrantStore.storageKey),
      contains('acct-1'),
    );
  });

  test(
    'clear reports an unreadable affected record without claiming a clear',
    () async {
      await store.grant(
        skinKey: 'skin:a',
        skinLabel: 'A',
        accountId: 'acct-1',
        installationId: 'install-a',
      );
      credentials.failingDeleteKey = ShotPublicationGrantStore.storageKey;
      credentials.remainingDeleteFailures = 10;
      credentials.failingWriteKey = ShotPublicationGrantStore.storageKey;
      credentials.remainingWriteFailures = 10;
      credentials.failingReadKey = ShotPublicationGrantStore.storageKey;
      credentials.remainingReadFailures = 10;

      final result = await store.clear();

      expect(result.confirmed, isFalse);
      expect(result.affectedUnknown, isTrue);
      expect(result.affected.single.installationId, 'install-a');
    },
  );

  test(
    'a fresh store cannot enumerate an unreadable affected record',
    () async {
      await store.grant(
        skinKey: 'skin:a',
        skinLabel: 'A',
        accountId: 'acct-1',
        installationId: 'install-a',
      );
      final reloaded = ShotPublicationGrantStore(credentialStore: credentials);
      credentials.failingDeleteKey = ShotPublicationGrantStore.storageKey;
      credentials.remainingDeleteFailures = 10;
      credentials.failingWriteKey = ShotPublicationGrantStore.storageKey;
      credentials.remainingWriteFailures = 10;
      credentials.failingReadKey = ShotPublicationGrantStore.storageKey;
      credentials.remainingReadFailures = 10;

      final result = await reloaded.clear();

      expect(result.confirmed, isFalse);
      expect(result.affectedUnknown, isTrue);
      expect(result.affected, isEmpty);
    },
  );

  test('a corrupt record is reported as unreadable affected grants', () async {
    await credentials.write(
      key: ShotPublicationGrantStore.storageKey,
      value: '{nope',
    );
    credentials.failingDeleteKey = ShotPublicationGrantStore.storageKey;
    credentials.remainingDeleteFailures = 10;
    credentials.failingWriteKey = ShotPublicationGrantStore.storageKey;
    credentials.remainingWriteFailures = 10;

    final result = await store.clear();

    expect(result.confirmed, isFalse);
    expect(result.affectedUnknown, isTrue);
    expect(result.affected, isEmpty);
  });

  test(
    'a silently ignored delete with a failed overwrite is not confirmed',
    () async {
      await store.grant(
        skinKey: 'skin:a',
        skinLabel: 'A',
        accountId: 'acct-1',
        installationId: 'install-a',
      );
      credentials.droppingDeleteKey = ShotPublicationGrantStore.storageKey;
      credentials.remainingDroppedDeletes = 10;
      credentials.failingWriteKey = ShotPublicationGrantStore.storageKey;
      credentials.remainingWriteFailures = 10;

      final result = await store.clear();

      expect(result.confirmed, isFalse);
      expect(result.affectedUnknown, isFalse);
      expect(result.affected.single.skinKey, 'skin:a');
    },
  );

  test(
    'clear keeps the cache empty after an in-flight load drains on a confirmed '
    'delete',
    () async {
      final gated = _GatedCredentialStore();
      final seeder = ShotPublicationGrantStore(credentialStore: gated);
      await seeder.grant(
        skinKey: 'skin:a',
        skinLabel: 'A',
        accountId: 'acct-1',
        installationId: 'install-a',
      );
      final fresh = ShotPublicationGrantStore(credentialStore: gated);
      final gate = Completer<void>();
      gated.readGate = gate;

      final inFlightHas = fresh.has('skin:a', 'install-a', 'acct-1');
      await gated.readStarted.future;
      final clearing = fresh.clear();
      gate.complete();

      expect(await inFlightHas, isTrue);
      expect((await clearing).confirmed, isTrue);
      expect(
        await gated.read(key: ShotPublicationGrantStore.storageKey),
        isNull,
      );
      expect(fresh.hasCached('skin:a', 'install-a', 'acct-1'), isFalse);
      expect(await fresh.has('skin:a', 'install-a', 'acct-1'), isFalse);
      expect(await fresh.list('acct-1'), isEmpty);

      await fresh.grant(
        skinKey: 'skin:b',
        skinLabel: 'B',
        accountId: 'acct-2',
        installationId: 'install-b',
      );
      expect(fresh.hasCached('skin:b', 'install-b', 'acct-2'), isTrue);
      expect(await fresh.has('skin:b', 'install-b', 'acct-2'), isTrue);
      expect((await fresh.list('acct-2')).single.skinKey, 'skin:b');
    },
  );

  test('clear keeps the cache empty after an in-flight write drains on a '
      'confirmed delete', () async {
    final gated = _GatedCredentialStore();
    final fresh = ShotPublicationGrantStore(credentialStore: gated);
    final gate = Completer<void>();
    gated.writeGate = gate;

    final inFlightGrant = fresh.grant(
      skinKey: 'skin:a',
      skinLabel: 'A',
      accountId: 'acct-1',
      installationId: 'install-a',
    );
    await gated.writeStarted.future;
    final clearing = fresh.clear();
    gate.complete();
    await inFlightGrant;

    expect((await clearing).confirmed, isTrue);
    expect(await gated.read(key: ShotPublicationGrantStore.storageKey), isNull);
    expect(fresh.hasCached('skin:a', 'install-a', 'acct-1'), isFalse);
    expect(await fresh.has('skin:a', 'install-a', 'acct-1'), isFalse);
    expect(await fresh.list('acct-1'), isEmpty);
  });

  test(
    'an unconfirmed clear drops the stale cache left by an in-flight load',
    () async {
      final gated = _GatedCredentialStore();
      final seeder = ShotPublicationGrantStore(credentialStore: gated);
      await seeder.grant(
        skinKey: 'skin:a',
        skinLabel: 'A',
        accountId: 'acct-1',
        installationId: 'install-a',
      );
      gated.failingDeleteKey = ShotPublicationGrantStore.storageKey;
      gated.remainingDeleteFailures = 10;
      gated.failingWriteKey = ShotPublicationGrantStore.storageKey;
      gated.remainingWriteFailures = 10;
      final fresh = ShotPublicationGrantStore(credentialStore: gated);
      final gate = Completer<void>();
      gated.readGate = gate;

      final inFlightHas = fresh.has('skin:a', 'install-a', 'acct-1');
      await gated.readStarted.future;
      final clearing = fresh.clear();
      gate.complete();

      expect(await inFlightHas, isTrue);
      final result = await clearing;

      expect(result.confirmed, isFalse);
      expect(result.affected.single.installationId, 'install-a');
      expect(fresh.hasCached('skin:a', 'install-a', 'acct-1'), isFalse);
      expect(await fresh.has('skin:a', 'install-a', 'acct-1'), isFalse);
      expect(await fresh.list('acct-1'), isEmpty);
      expect(
        await gated.read(key: ShotPublicationGrantStore.storageKey),
        contains('acct-1'),
      );
    },
  );

  test('reconcile prunes grants whose installation is gone', () async {
    await store.grant(
      skinKey: 'skin:a',
      skinLabel: 'A',
      accountId: 'acct-1',
      installationId: 'install-a',
    );
    await store.grant(
      skinKey: 'skin:b',
      skinLabel: 'B',
      accountId: 'acct-1',
      installationId: 'install-b',
    );
    await store.has('skin:a', 'install-a', 'acct-1');
    final generation = store.generation;

    final pending = store.reconcileInstallations({
      'skin:a': 'install-a2',
      'skin:b': 'install-b',
    });
    expect(store.generation, greaterThan(generation));
    await pending;

    expect(await store.has('skin:a', 'install-a', 'acct-1'), isFalse);
    expect(await store.has('skin:a', 'install-a2', 'acct-1'), isFalse);
    expect(await store.has('skin:b', 'install-b', 'acct-1'), isTrue);
  });

  test('a corrupt record yields no grants', () async {
    await credentials.write(
      key: ShotPublicationGrantStore.storageKey,
      value: '{nope',
    );

    expect(await store.has('skin:a', 'install-a', 'acct-1'), isFalse);
  });
}

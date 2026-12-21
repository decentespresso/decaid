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

  @override
  Future<String?> read({required String key}) => _inner.read(key: key);

  @override
  Future<void> write({required String key, required String value}) async {
    if (key == failingWriteKey && (remainingWriteFailures ?? 0) > 0) {
      remainingWriteFailures = remainingWriteFailures! - 1;
      throw StateError('write failed');
    }
    await _inner.write(key: key, value: value);
  }

  @override
  Future<void> delete({required String key}) => _inner.delete(key: key);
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
      await clearing;

      expect(await store.has('skin:a', 'install-a', 'acct-1'), isFalse);
      expect(await store.has('skin:b', 'install-b', 'acct-2'), isFalse);
      expect(
        await credentials.read(key: ShotPublicationGrantStore.storageKey),
        isNull,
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

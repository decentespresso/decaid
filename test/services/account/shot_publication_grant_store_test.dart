import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/services/account/account_consent_store.dart';
import 'package:reaprime/src/services/account/shot_publication_grant_store.dart';

import 'decent_proxy_service_test.dart' show FakeCredentialStore;

void main() {
  late FakeCredentialStore credentials;
  late ShotPublicationGrantStore store;

  setUp(() {
    credentials = FakeCredentialStore();
    store = ShotPublicationGrantStore(credentialStore: credentials);
  });

  test('an upgrade with remembered account consent has no grants', () async {
    await credentials.write(
      key: 'account_proxy_consent',
      value: jsonEncode({'skin:streamline': 'allowed', 'api:x': 'allowed'}),
    );

    expect(await store.has('skin:streamline', 'acct-1'), isFalse);
    expect(await store.list('acct-1'), isEmpty);
  });

  test('a grant applies only to its skin and account', () async {
    await store.grant(skinKey: 'skin:a', skinLabel: 'A', accountId: 'acct-1');

    expect(await store.has('skin:a', 'acct-1'), isTrue);
    expect(await store.has('skin:b', 'acct-1'), isFalse);
    expect(await store.has('skin:a', 'acct-2'), isFalse);
  });

  test('grants persist across store instances', () async {
    await store.grant(skinKey: 'skin:a', skinLabel: 'A', accountId: 'acct-1');

    final reloaded = ShotPublicationGrantStore(credentialStore: credentials);
    expect(await reloaded.has('skin:a', 'acct-1'), isTrue);
    expect((await reloaded.list('acct-1')).single.skinLabel, 'A');
  });

  test('revoking a grant keeps account read consent', () async {
    final consent = AccountConsentStore(credentialStore: credentials);
    await consent.write('skin:a', AccountConsentDecision.allowed);
    await store.grant(skinKey: 'skin:a', skinLabel: 'A', accountId: 'acct-1');
    final generation = store.generation;

    await store.revoke('skin:a', 'acct-1');

    expect(await store.has('skin:a', 'acct-1'), isFalse);
    expect(store.generation, greaterThan(generation));
    expect(
      await AccountConsentStore(credentialStore: credentials).read('skin:a'),
      AccountConsentDecision.allowed,
    );
  });

  test('clear removes every grant and bumps the generation', () async {
    await store.grant(skinKey: 'skin:a', skinLabel: 'A', accountId: 'acct-1');
    await store.grant(skinKey: 'skin:b', skinLabel: 'B', accountId: 'acct-2');
    final generation = store.generation;

    await store.clear();

    expect(await store.has('skin:a', 'acct-1'), isFalse);
    expect(await store.has('skin:b', 'acct-2'), isFalse);
    expect(store.generation, greaterThan(generation));
    expect(await credentials.read(key: 'shot_publication_grants'), isNull);
  });

  test('a corrupt record yields no grants', () async {
    await credentials.write(key: 'shot_publication_grants', value: '{nope');

    expect(await store.has('skin:a', 'acct-1'), isFalse);
  });
}

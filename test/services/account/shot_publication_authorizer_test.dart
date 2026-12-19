import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/services/account/proxy_token_service.dart';
import 'package:reaprime/src/services/account/shot_publication_authorizer.dart';
import 'package:reaprime/src/services/account/shot_publication_grant_store.dart';

import 'decent_proxy_service_test.dart' show FakeCredentialStore;

const _skin = ProxyCaller(
  id: 'skin:streamline',
  scopes: {ProxyTokenService.scopeAccountProxy},
  label: 'Streamline',
);

void main() {
  late ShotPublicationGrantStore grants;
  late SkinHostContextRegistry contexts;
  late Map<String, ProxyCaller> tokens;
  late String? accountId;
  late int? activePort;
  late DateTime now;
  late List<ShotPublicationPromptDetails> prompts;
  late Future<ShotPublicationChoice?> Function(ShotPublicationPromptDetails)
  answer;

  setUp(() {
    grants = ShotPublicationGrantStore(credentialStore: FakeCredentialStore());
    contexts = SkinHostContextRegistry();
    tokens = {'skin-token': _skin};
    accountId = 'acct-1';
    activePort = 3001;
    now = DateTime(2026, 12, 18, 12);
    prompts = [];
    answer = (_) async => ShotPublicationChoice.publishOnce;
  });

  ShotPublicationAuthorizer build() => ShotPublicationAuthorizer(
    grants: grants,
    contexts: contexts,
    prompt: (details) {
      prompts.add(details);
      return answer(details);
    },
    currentAccountId: () async => accountId,
    activeSkinPort: () => activePort,
    resolveToken: (token) => tokens[token],
    now: () => now,
  );

  Future<void> authorize(
    ShotPublicationAuthorizer authorizer, {
    String token = 'skin-token',
    String? hostContext,
    String shotId = '1700000000',
  }) => authorizer.authorize(
    token: token,
    hostContext: hostContext,
    serial: 'DE1-123',
    shotId: shotId,
  );

  test('only skin callers may publish', () async {
    tokens['api-token'] = const ProxyCaller(
      id: 'api:my-client',
      scopes: {
        ProxyTokenService.scopeAccountProxy,
        ProxyTokenService.scopeAccountProxyWrite,
      },
    );
    tokens['plugin-token'] = const ProxyCaller(
      id: 'plugin:shot-upload',
      scopes: {ProxyTokenService.scopeAccountProxy},
    );
    final authorizer = build();

    for (final token in ['api-token', 'plugin-token']) {
      await expectLater(
        authorize(authorizer, token: token),
        throwsA(isA<ShotPublicationNotPermittedException>()),
      );
    }
    await expectLater(
      authorize(authorizer, token: 'unknown'),
      throwsA(isA<ShotPublicationNotPermittedException>()),
    );
    expect(prompts, isEmpty);
  });

  test('an approved single publication stores no grant', () async {
    final authorizer = build();

    await authorize(authorizer);

    expect(prompts.single.skinLabel, 'Streamline');
    expect(prompts.single.serial, 'DE1-123');
    expect(prompts.single.shotId, '1700000000');
    expect(prompts.single.offerAlwaysAllow, isFalse);
    expect(await grants.has('skin:streamline', 'acct-1'), isFalse);
  });

  test('each request needs its own approval', () async {
    final authorizer = build();

    await authorize(authorizer);
    await authorize(authorizer, shotId: '1700000001');

    expect(prompts.map((p) => p.shotId), ['1700000000', '1700000001']);
  });

  for (final choice in [ShotPublicationChoice.deny, null]) {
    test('a ${choice?.name ?? 'dismissed or expired'} prompt denies', () async {
      answer = (_) async => choice;

      await expectLater(
        authorize(build()),
        throwsA(isA<ShotPublicationDeniedException>()),
      );
    });
  }

  test('an unavailable prompt fails closed', () async {
    answer = (_) async => throw ShotPublicationUnavailableException();

    await expectLater(
      authorize(build()),
      throwsA(isA<ShotPublicationUnavailableException>()),
    );
  });

  test('a denial starts a cooldown for that caller', () async {
    final authorizer = build();
    answer = (_) async => ShotPublicationChoice.deny;
    await expectLater(
      authorize(authorizer),
      throwsA(isA<ShotPublicationDeniedException>()),
    );

    answer = (_) async => ShotPublicationChoice.publishOnce;
    now = now.add(const Duration(seconds: 5));
    await expectLater(
      authorize(authorizer),
      throwsA(isA<ShotPublicationBusyException>()),
    );
    expect(prompts, hasLength(1));

    now = now.add(const Duration(seconds: 6));
    await authorize(authorizer);
    expect(prompts, hasLength(2));
  });

  test('a second request while a prompt is pending is refused', () async {
    final pending = Completer<ShotPublicationChoice?>();
    answer = (_) => pending.future;
    final authorizer = build();

    final first = authorize(authorizer);
    await Future<void>.delayed(Duration.zero);
    await expectLater(
      authorize(authorizer, shotId: '1700000001'),
      throwsA(isA<ShotPublicationBusyException>()),
    );

    pending.complete(ShotPublicationChoice.publishOnce);
    await first;
    expect(prompts, hasLength(1));
  });

  group('persistent grant', () {
    setUp(() => contexts.register('nonce-1', 3001));

    test('always-allow from the embedded skin stores a grant', () async {
      answer = (_) async => ShotPublicationChoice.alwaysAllow;
      final authorizer = build();

      await authorize(authorizer, hostContext: 'nonce-1');
      await authorize(authorizer, hostContext: 'nonce-1', shotId: '17');

      expect(prompts.single.offerAlwaysAllow, isTrue);
      expect(await grants.has('skin:streamline', 'acct-1'), isTrue);
      expect((await grants.list('acct-1')).single.skinLabel, 'Streamline');
    });

    test(
      'always-allow without the host context is a single approval',
      () async {
        answer = (_) async => ShotPublicationChoice.alwaysAllow;

        await authorize(build(), hostContext: 'forged');

        expect(prompts.single.offerAlwaysAllow, isFalse);
        expect(await grants.has('skin:streamline', 'acct-1'), isFalse);
      },
    );

    test('a grant is not exercised without the current host context', () async {
      await grants.grant(
        skinKey: 'skin:streamline',
        skinLabel: 'Streamline',
        accountId: 'acct-1',
      );
      final authorizer = build();

      await authorize(authorizer);
      await authorize(authorizer, hostContext: 'other');
      activePort = 3002;
      await authorize(authorizer, hostContext: 'nonce-1');
      activePort = 3001;
      contexts.unregister('nonce-1');
      await authorize(authorizer, hostContext: 'nonce-1');

      expect(prompts, hasLength(4));
    });

    test('a grant for another skin or account does not apply', () async {
      await grants.grant(
        skinKey: 'skin:other',
        skinLabel: 'Other',
        accountId: 'acct-1',
      );
      await grants.grant(
        skinKey: 'skin:streamline',
        skinLabel: 'Streamline',
        accountId: 'acct-2',
      );

      await authorize(build(), hostContext: 'nonce-1');

      expect(prompts, hasLength(1));
    });

    test('a revoked grant prompts again', () async {
      await grants.grant(
        skinKey: 'skin:streamline',
        skinLabel: 'Streamline',
        accountId: 'acct-1',
      );
      final authorizer = build();
      await authorize(authorizer, hostContext: 'nonce-1');
      expect(prompts, isEmpty);

      await grants.revoke('skin:streamline', 'acct-1');
      await authorize(authorizer, hostContext: 'nonce-1');

      expect(prompts, hasLength(1));
    });
  });

  group('changes while the prompt is open', () {
    Future<void> expectChanged(void Function() change) async {
      answer = (_) async {
        change();
        return ShotPublicationChoice.publishOnce;
      };
      await expectLater(
        authorize(build()),
        throwsA(isA<ShotPublicationChangedException>()),
      );
    }

    test('a rotated skin token invalidates the approval', () {
      return expectChanged(() => tokens.remove('skin-token'));
    });

    test('a token for another skin invalidates the approval', () {
      return expectChanged(
        () => tokens['skin-token'] = const ProxyCaller(
          id: 'skin:other',
          scopes: {ProxyTokenService.scopeAccountProxy},
        ),
      );
    });

    test('an account switch invalidates the approval', () {
      return expectChanged(() => accountId = 'acct-2');
    });

    test('an unlinked account invalidates the approval', () {
      return expectChanged(() => accountId = null);
    });

    test(
      'always-allow does not store a grant after an account switch',
      () async {
        contexts.register('nonce-1', 3001);
        answer = (_) async {
          accountId = 'acct-2';
          return ShotPublicationChoice.alwaysAllow;
        };

        await expectLater(
          authorize(build(), hostContext: 'nonce-1'),
          throwsA(isA<ShotPublicationChangedException>()),
        );
        expect(await grants.has('skin:streamline', 'acct-1'), isFalse);
        expect(await grants.has('skin:streamline', 'acct-2'), isFalse);
      },
    );
  });

  test('no linked account is refused before prompting', () async {
    accountId = null;

    await expectLater(
      authorize(build()),
      throwsA(isA<ShotPublicationChangedException>()),
    );
    expect(prompts, isEmpty);
  });
}

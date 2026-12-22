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
  late Map<String, ProxyCaller> tokens;
  late String? accountId;
  late int accountGeneration;
  late ShotPublicationHostView? activeView;
  late bool sessionLive;
  late DateTime now;
  late List<ShotPublicationPromptDetails> prompts;
  late Future<ShotPublicationChoice?> Function(ShotPublicationPromptDetails)
  answer;

  setUp(() {
    grants = ShotPublicationGrantStore(credentialStore: FakeCredentialStore());
    tokens = {'skin-token': _skin};
    accountId = 'acct-1';
    accountGeneration = 1;
    activeView = const ShotPublicationHostView(
      skinKey: 'skin:streamline',
      skinLabel: 'Streamline',
      installationId: 'install-1',
      port: 3001,
      servingGeneration: 1,
    );
    sessionLive = true;
    now = DateTime(2026, 12, 18, 12);
    prompts = [];
    answer = (_) async => ShotPublicationChoice.publishOnce;
  });

  ShotPublicationAuthorizer build() => ShotPublicationAuthorizer(
    grants: grants,
    prompt: (details) {
      prompts.add(details);
      return answer(details);
    },
    currentAccountId: () async => accountId,
    accountGeneration: () => accountGeneration,
    resolveToken: (token) => tokens[token],
    activeHostView: () => activeView,
    now: () => now,
  );

  ShotPublicationHostSession session({int port = 3001}) =>
      ShotPublicationHostSession(port: port, isLive: () => sessionLive);

  Future<ShotPublicationAuthorization> authorizeHttp(
    ShotPublicationAuthorizer authorizer, {
    String token = 'skin-token',
    String callerId = 'skin:streamline',
    String shotId = '1700000000',
  }) => authorizer.authorizeFromHttp(
    token: token,
    callerId: callerId,
    serial: 'DE1-123',
    shotId: shotId,
  );

  Future<ShotPublicationAuthorization> authorizeHost(
    ShotPublicationAuthorizer authorizer, {
    String shotId = '1700000000',
    int port = 3001,
  }) => authorizer.authorizeFromHost(
    session: session(port: port),
    serial: 'DE1-123',
    shotId: shotId,
  );

  test('only skin callers may publish over HTTP', () async {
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
        authorizeHttp(authorizer, token: token, callerId: tokens[token]!.id),
        throwsA(isA<ShotPublicationNotPermittedException>()),
      );
    }
    await expectLater(
      authorizeHttp(authorizer, token: 'unknown', callerId: 'skin:streamline'),
      throwsA(isA<ShotPublicationNotPermittedException>()),
    );
    await expectLater(
      authorizeHttp(authorizer, callerId: 'skin:other'),
      throwsA(isA<ShotPublicationNotPermittedException>()),
    );
    expect(prompts, isEmpty);
  });

  test(
    'a single HTTP approval stores no grant and never offers always allow',
    () async {
      await grants.grant(
        skinKey: 'skin:streamline',
        skinLabel: 'Streamline',
        accountId: 'acct-1',
        installationId: 'install-1',
      );
      final authorizer = build();

      await authorizeHttp(authorizer);

      expect(prompts.single.skinLabel, 'Streamline');
      expect(prompts.single.serial, 'DE1-123');
      expect(prompts.single.shotId, '1700000000');
      expect(prompts.single.offerAlwaysAllow, isFalse);
    },
  );

  test('an HTTP caller cannot exercise an existing persistent grant', () async {
    await grants.grant(
      skinKey: 'skin:streamline',
      skinLabel: 'Streamline',
      accountId: 'acct-1',
      installationId: 'install-1',
    );
    final authorizer = build();

    await authorizeHttp(authorizer);
    await authorizeHttp(authorizer, shotId: '1700000001');

    expect(prompts, hasLength(2));
  });

  test('each request needs its own approval', () async {
    final authorizer = build();

    await authorizeHttp(authorizer);
    await authorizeHttp(authorizer, shotId: '1700000001');

    expect(prompts.map((p) => p.shotId), ['1700000000', '1700000001']);
  });

  for (final choice in [ShotPublicationChoice.deny, null]) {
    test('a ${choice?.name ?? 'dismissed or expired'} prompt denies', () async {
      answer = (_) async => choice;

      await expectLater(
        authorizeHttp(build()),
        throwsA(isA<ShotPublicationDeniedException>()),
      );
    });
  }

  test('an unavailable prompt fails closed', () async {
    answer = (_) async => throw ShotPublicationUnavailableException();

    await expectLater(
      authorizeHttp(build()),
      throwsA(isA<ShotPublicationUnavailableException>()),
    );
  });

  test('a denial starts a cooldown for that caller', () async {
    final authorizer = build();
    answer = (_) async => ShotPublicationChoice.deny;
    await expectLater(
      authorizeHttp(authorizer),
      throwsA(isA<ShotPublicationDeniedException>()),
    );

    answer = (_) async => ShotPublicationChoice.publishOnce;
    now = now.add(const Duration(seconds: 5));
    await expectLater(
      authorizeHttp(authorizer),
      throwsA(isA<ShotPublicationBusyException>()),
    );
    expect(prompts, hasLength(1));

    now = now.add(const Duration(seconds: 6));
    await authorizeHttp(authorizer);
    expect(prompts, hasLength(2));
  });

  test('a second request while a prompt is pending is refused', () async {
    final pending = Completer<ShotPublicationChoice?>();
    answer = (_) => pending.future;
    final authorizer = build();

    final first = authorizeHttp(authorizer);
    await Future<void>.delayed(Duration.zero);
    await expectLater(
      authorizeHttp(authorizer, shotId: '1700000001'),
      throwsA(isA<ShotPublicationBusyException>()),
    );

    pending.complete(ShotPublicationChoice.publishOnce);
    await first;
    expect(prompts, hasLength(1));
  });

  group('host bridge', () {
    test(
      'always allow stores a grant bound to the live installation',
      () async {
        answer = (_) async => ShotPublicationChoice.alwaysAllow;
        final authorizer = build();

        await authorizeHost(authorizer);
        await authorizeHost(authorizer, shotId: '17');

        expect(prompts.single.offerAlwaysAllow, isTrue);
        expect(
          await grants.has('skin:streamline', 'install-1', 'acct-1'),
          isTrue,
        );
        expect((await grants.list('acct-1')).single.skinLabel, 'Streamline');
      },
    );

    test(
      'a grant is exercised only by the live host view and installation',
      () async {
        await grants.grant(
          skinKey: 'skin:streamline',
          skinLabel: 'Streamline',
          accountId: 'acct-1',
          installationId: 'install-1',
        );
        final authorizer = build();

        await authorizeHost(authorizer);
        expect(prompts, isEmpty);

        sessionLive = false;
        await expectLater(
          authorizeHost(authorizer, shotId: '2'),
          throwsA(isA<ShotPublicationChangedException>()),
        );
        sessionLive = true;
        activeView = const ShotPublicationHostView(
          skinKey: 'skin:streamline',
          skinLabel: 'Streamline',
          installationId: 'install-2',
          port: 3001,
          servingGeneration: 1,
        );
        await authorizeHost(authorizer, shotId: '3');
        activeView = const ShotPublicationHostView(
          skinKey: 'skin:streamline',
          skinLabel: 'Streamline',
          installationId: 'install-1',
          port: 3001,
          servingGeneration: 2,
        );
        await authorizeHost(authorizer, shotId: '4');
        await expectLater(
          authorizeHost(authorizer, shotId: '5', port: 3002),
          throwsA(isA<ShotPublicationChangedException>()),
        );

        expect(prompts, hasLength(1));
      },
    );

    test('a grant for another skin or account does not apply', () async {
      await grants.grant(
        skinKey: 'skin:other',
        skinLabel: 'Other',
        accountId: 'acct-1',
        installationId: 'install-1',
      );
      await grants.grant(
        skinKey: 'skin:streamline',
        skinLabel: 'Streamline',
        accountId: 'acct-2',
        installationId: 'install-1',
      );

      await authorizeHost(build());

      expect(prompts, hasLength(1));
    });

    test('a revoked grant prompts again', () async {
      await grants.grant(
        skinKey: 'skin:streamline',
        skinLabel: 'Streamline',
        accountId: 'acct-1',
        installationId: 'install-1',
      );
      final authorizer = build();
      await authorizeHost(authorizer);
      expect(prompts, isEmpty);

      await grants.revoke('skin:streamline', 'acct-1');
      answer = (_) async => ShotPublicationChoice.publishOnce;
      await authorizeHost(authorizer);

      expect(prompts, hasLength(1));
    });

    test('a null-bound host session cannot use a persistent grant', () async {
      activeView = const ShotPublicationHostView(
        skinKey: 'skin:streamline',
        skinLabel: 'Streamline',
        installationId: 'install-2',
        port: 3001,
        servingGeneration: 1,
      );
      await grants.grant(
        skinKey: 'skin:streamline',
        skinLabel: 'Streamline',
        accountId: 'acct-1',
        installationId: 'install-2',
      );
      final authorization = await build().authorizeFromHost(
        session: ShotPublicationHostSession(
          port: 3001,
          boundView: const ShotPublicationHostView(
            skinKey: 'skin:streamline',
            skinLabel: 'Streamline',
            installationId: null,
            port: 3001,
            servingGeneration: 1,
          ),
          isLive: () => sessionLive,
        ),
        serial: 'DE1-123',
        shotId: '1700000000',
      );

      expect(authorization.usedGrant, isFalse);
      expect(prompts.single.offerAlwaysAllow, isFalse);
    });

    test(
      'without an installation identity persistent permission is not offered',
      () async {
        activeView = const ShotPublicationHostView(
          skinKey: 'skin:path:abc',
          skinLabel: 'Local skin',
          installationId: null,
          port: 3001,
          servingGeneration: 1,
        );
        answer = (_) async => ShotPublicationChoice.alwaysAllow;

        await authorizeHost(build());

        expect(prompts.single.offerAlwaysAllow, isFalse);
        expect(await grants.list('acct-1'), isEmpty);
      },
    );

    test('a stale session is rejected before prompting', () async {
      sessionLive = false;

      await expectLater(
        authorizeHost(build()),
        throwsA(isA<ShotPublicationChangedException>()),
      );
      expect(prompts, isEmpty);
    });
  });

  group('changes while the prompt is open', () {
    Future<void> expectChanged(void Function() change) async {
      answer = (_) async {
        change();
        return ShotPublicationChoice.publishOnce;
      };
      await expectLater(
        authorizeHttp(build()),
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

    test('an account generation change invalidates the approval', () {
      return expectChanged(() => accountGeneration = 2);
    });

    test('an unlinked account invalidates the approval', () {
      return expectChanged(() => accountId = null);
    });

    test('grant revocation invalidates a pending approval', () {
      return expectChanged(() => grants.revoke('skin:other', 'acct-9'));
    });
  });

  group('host changes while the prompt is open', () {
    Future<void> expectHostChanged(void Function() change) async {
      answer = (_) async {
        change();
        return ShotPublicationChoice.alwaysAllow;
      };
      await expectLater(
        authorizeHost(build()),
        throwsA(isA<ShotPublicationChangedException>()),
      );
      expect(await grants.list('acct-1'), isEmpty);
    }

    test('a navigated or disposed view invalidates the approval', () {
      return expectHostChanged(() => sessionLive = false);
    });

    test('a replacement installation invalidates the approval', () {
      return expectHostChanged(
        () => activeView = const ShotPublicationHostView(
          skinKey: 'skin:streamline',
          skinLabel: 'Streamline',
          installationId: 'install-2',
          port: 3001,
          servingGeneration: 1,
        ),
      );
    });

    test('an account switch invalidates the approval', () {
      return expectHostChanged(() => accountGeneration = 2);
    });

    test('a serving generation change invalidates the approval', () {
      return expectHostChanged(
        () => activeView = const ShotPublicationHostView(
          skinKey: 'skin:streamline',
          skinLabel: 'Streamline',
          installationId: 'install-1',
          port: 3001,
          servingGeneration: 2,
        ),
      );
    });
  });

  group('dispatch authorization', () {
    test('a single-use approval cannot be reused', () async {
      final authorization = await authorizeHttp(build());

      authorization.claim();
      expect(
        authorization.claim,
        throwsA(isA<ShotPublicationChangedException>()),
      );
    });

    test(
      'HTTP approval is invalidated by a token change before dispatch',
      () async {
        final authorization = await authorizeHttp(build());
        final replaced = await authorizeHttp(build());

        expect(authorization.checkBeforeDispatch(), isTrue);
        tokens.remove('skin-token');
        expect(authorization.checkBeforeDispatch(), isFalse);
        expect(authorization.invalidated, isTrue);
        expect(replaced.checkBeforeDispatch(), isFalse);
      },
    );

    test(
      'account and grant generation changes invalidate before dispatch',
      () async {
        final authorization = await authorizeHttp(build());

        accountGeneration = 2;
        expect(authorization.checkBeforeDispatch(), isFalse);
      },
    );

    test('grant generation change invalidates a pending approval', () async {
      final authorization = await authorizeHttp(build());

      await grants.revoke('skin:other', 'acct-2');
      expect(authorization.checkBeforeDispatch(), isFalse);
    });

    test(
      'after dispatch starts changes do not reclassify the outcome',
      () async {
        final authorization = await authorizeHttp(build());
        expect(authorization.checkBeforeDispatch(), isTrue);
        authorization.markDispatched();

        tokens.remove('skin-token');
        accountGeneration = 9;
        await grants.clear();

        expect(authorization.checkBeforeDispatch(), isTrue);
        expect(authorization.invalidated, isFalse);
      },
    );

    test(
      'host grant approval requires the live view and grant until dispatch',
      () async {
        await grants.grant(
          skinKey: 'skin:streamline',
          skinLabel: 'Streamline',
          accountId: 'acct-1',
          installationId: 'install-1',
        );
        final authorization = await authorizeHost(build());
        expect(authorization.usedGrant, isTrue);
        expect(authorization.checkBeforeDispatch(), isTrue);

        await grants.revoke('skin:streamline', 'acct-1');
        expect(authorization.checkBeforeDispatch(), isFalse);
      },
    );

    test(
      'a disposed host view invalidates the approval before dispatch',
      () async {
        await grants.grant(
          skinKey: 'skin:streamline',
          skinLabel: 'Streamline',
          accountId: 'acct-1',
          installationId: 'install-1',
        );
        final authorization = await authorizeHost(build());
        expect(authorization.checkBeforeDispatch(), isTrue);

        sessionLive = false;
        expect(authorization.checkBeforeDispatch(), isFalse);
      },
    );
  });

  test('no linked account is refused before prompting', () async {
    accountId = null;

    await expectLater(
      authorizeHttp(build()),
      throwsA(isA<ShotPublicationChangedException>()),
    );
    expect(prompts, isEmpty);
  });
}

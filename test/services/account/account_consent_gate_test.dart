import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/services/account/account_consent_gate.dart';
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

  Object? deleteError;

  void holdReads() => _readGate = Completer<void>();

  void holdWrites() => _writeGate = Completer<void>();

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

  @override
  Future<String?> read({required String key}) async {
    operations.add('read:$key');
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
    final error = deleteError;
    if (error != null) throw error;
    values.remove(key);
  }
}

const _consentKey = 'account_proxy_consent';

void main() {
  late _GatedCredentialStore credentials;
  late AccountConsentStore store;
  late List<String> prompts;

  setUp(() {
    credentials = _GatedCredentialStore();
    store = AccountConsentStore(credentialStore: credentials);
    prompts = [];
  });

  AccountConsentGate gate({
    Future<AccountConsentDecision?> Function(String label)? prompt,
    Set<String> trustedConsentKeys = const {},
    bool trustAllConsent = false,
  }) => AccountConsentGate(
    store: store,
    prompt:
        prompt ??
        (label) async {
          prompts.add(label);
          return AccountConsentDecision.allowed;
        },
    trustedConsentKeys: trustedConsentKeys,
    trustAllConsent: trustAllConsent,
  );

  test('prompts once and remembers an installed skin allow', () async {
    final consent = gate();
    consent.registerCallerLabel('skin:aileen', 'Aileen');

    expect(await consent.requireConsent('skin:aileen'), isTrue);
    expect(await consent.requireConsent('skin:aileen'), isTrue);
    expect(prompts, ['Aileen']);
    expect(await store.read('skin:aileen'), AccountConsentDecision.allowed);
  });

  test('remembers an explicit deny', () async {
    final consent = gate(
      prompt: (label) async {
        prompts.add(label);
        return AccountConsentDecision.denied;
      },
    );

    expect(await consent.requireConsent('api:laptop'), isFalse);
    expect(await consent.requireConsent('api:laptop'), isFalse);
    expect(prompts, ['API client "laptop"']);
    expect(await store.read('api:laptop'), AccountConsentDecision.denied);
  });

  test('a different skin id cannot inherit consent', () async {
    final consent = gate();
    consent.registerCallerLabel('skin:aileen', 'Aileen');
    consent.registerCallerLabel('skin:streamline', 'Streamline');

    expect(await consent.requireConsent('skin:aileen'), isTrue);
    expect(await consent.requireConsent('skin:streamline'), isTrue);

    expect(prompts, ['Aileen', 'Streamline']);
  });

  test('a custom skin path is hashed instead of persisted', () async {
    final skin = const ActiveSkinConsent(
      name: 'Custom skin',
      path: r'C:\Users\rea\private-skin',
    );

    final consent = gate();
    consent.registerCallerLabel(skin.key, skin.name);

    expect(await consent.requireConsent(skin.key), isTrue);

    final persisted = credentials.values['account_proxy_consent']!;
    expect(persisted, contains('skin:path:'));
    expect(persisted, isNot(contains('private-skin')));
  });

  test('concurrent requests for one caller share one prompt', () async {
    final decision = Completer<AccountConsentDecision?>();
    var promptCount = 0;
    final consent = gate(
      prompt: (_) {
        promptCount++;
        return decision.future;
      },
    );

    final first = consent.requireConsent('plugin:dye2');
    final second = consent.requireConsent('plugin:dye2');
    await pumpEventQueue();
    expect(promptCount, 1);

    decision.complete(AccountConsentDecision.allowed);
    expect(await Future.wait([first, second]), [isTrue, isTrue]);
  });

  test('timeout denial is not persisted', () async {
    final consent = gate(
      prompt: (label) async {
        prompts.add(label);
        return null;
      },
    );

    expect(await consent.requireConsent('plugin:dye2'), isFalse);
    expect(await consent.requireConsent('plugin:dye2'), isFalse);
    expect(prompts, ['Plugin "dye2"', 'Plugin "dye2"']);
    expect(await store.read('plugin:dye2'), isNull);
  });

  test('headless skin request denies without a wildcard decision', () async {
    expect(await gate().requireConsent('skin'), isFalse);
    expect(prompts, isEmpty);
  });

  test('trust-all permits a headless skin caller', () async {
    expect(
      await gate(trustAllConsent: true).requireConsent('skin:aileen'),
      isTrue,
    );
    expect(prompts, isEmpty);
  });

  test('rejects unsupported and empty caller identities', () async {
    final consent = gate(trustAllConsent: true);

    expect(await consent.requireConsent('unknown'), isFalse);
    expect(await consent.requireConsent('plugin:'), isFalse);
    expect(await consent.requireConsent('api:'), isFalse);
    expect(prompts, isEmpty);
  });

  test('session trust takes precedence over a persisted deny', () async {
    await store.write('api:station', AccountConsentDecision.denied);

    expect(
      await gate(trustedConsentKeys: {'api:station'})
          .requireConsent('api:station'),
      isTrue,
    );
    expect(prompts, isEmpty);
  });

  test('trust-all permits a caller without prompting or persistence', () async {
    expect(
      await gate(trustAllConsent: true).requireConsent('plugin:dye2'),
      isTrue,
    );
    expect(prompts, isEmpty);
    expect(await store.read('plugin:dye2'), isNull);
  });

  group('reset fencing', () {
    test(
      'a prompt resolving after a reset neither authorizes nor persists',
      () async {
        final decision = Completer<AccountConsentDecision?>();
        final consent = gate(
          prompt: (label) {
            prompts.add(label);
            return decision.future;
          },
        );

        final request = consent.requireConsent('api:laptop');
        await pumpEventQueue();
        expect(prompts, ['API client "laptop"']);

        await store.reset();
        decision.complete(AccountConsentDecision.allowed);

        expect(await request, isFalse);
        expect(
          await store.read('api:laptop'),
          isNull,
          reason: 'the fenced decision must not be remembered',
        );
        expect(
          credentials.operations.where((op) => op.startsWith('write')),
          isEmpty,
          reason: 'a late prompt after reset must not write any decision',
        );
        expect(credentials.values.containsKey(_consentKey), isFalse);
      },
    );

    test('coalesced requests started before a reset are all fenced', () async {
      final decision = Completer<AccountConsentDecision?>();
      var promptCount = 0;
      final consent = gate(
        prompt: (_) {
          promptCount++;
          return decision.future;
        },
      );

      final first = consent.requireConsent('plugin:dye2.reaplugin');
      final second = consent.requireConsent('plugin:dye2.reaplugin');
      await pumpEventQueue();
      expect(promptCount, 1);

      await store.reset();
      decision.complete(AccountConsentDecision.allowed);

      expect(await Future.wait([first, second]), [isFalse, isFalse]);
      expect(credentials.values.containsKey(_consentKey), isFalse);
    });

    test(
      'an in-flight read cannot authorize a request started before a reset',
      () async {
        credentials.values[_consentKey] = '{"api:laptop":"allowed"}';
        credentials.holdReads();
        final consent = gate();

        final request = consent.requireConsent('api:laptop');
        await pumpEventQueue();
        expect(credentials.operations, ['read:$_consentKey']);

        final reset = store.reset();
        await pumpEventQueue();
        credentials.releaseReads();

        expect(await request, isFalse);
        await reset;
        expect(prompts, isEmpty);
        expect(credentials.values.containsKey(_consentKey), isFalse);
      },
    );

    test(
      'a decision being persisted when the reset is requested is denied',
      () async {
        final consent = gate();
        credentials.holdWrites();

        final request = consent.requireConsent('api:factory');
        await pumpEventQueue();
        expect(credentials.operations, [
          'read:$_consentKey',
          'write:$_consentKey',
        ]);

        final reset = store.reset();
        expect(
          store.resetGeneration,
          1,
          reason: 'the fence must close when the reset is requested',
        );

        credentials.releaseWrites();
        await reset;

        expect(
          await request,
          isFalse,
          reason: 'PRE_RESET_WRITE_MUST_NOT_AUTHORIZE',
        );
        expect(credentials.values.containsKey(_consentKey), isFalse);
      },
    );

    test(
      'coalesced requests stay fenced while their decision is persisted',
      () async {
        final decision = Completer<AccountConsentDecision?>();
        var promptCount = 0;
        final consent = gate(
          prompt: (_) {
            promptCount++;
            return decision.future;
          },
        );

        final first = consent.requireConsent('plugin:dye2.reaplugin');
        final second = consent.requireConsent('plugin:dye2.reaplugin');
        await pumpEventQueue();
        expect(promptCount, 1);

        credentials.holdWrites();
        decision.complete(AccountConsentDecision.allowed);
        await pumpEventQueue();
        expect(credentials.operations.last, 'write:$_consentKey');

        final reset = store.reset();
        credentials.releaseWrites();
        await reset;

        expect(await Future.wait([first, second]), [isFalse, isFalse]);
        expect(credentials.values.containsKey(_consentKey), isFalse);
      },
    );

    test('a prompt resolving after a failed reset neither authorizes nor '
        'persists', () async {
      await store.write('skin:aileen', AccountConsentDecision.allowed);
      final decision = Completer<AccountConsentDecision?>();
      var promptCount = 0;
      final consent = gate(
        prompt: (_) {
          promptCount++;
          return decision.future;
        },
      );

      final request = consent.requireConsent('api:laptop');
      await pumpEventQueue();
      expect(promptCount, 1);

      credentials.deleteError = _StorageFailure();
      await expectLater(store.reset(), throwsA(isA<_StorageFailure>()));

      decision.complete(AccountConsentDecision.allowed);
      expect(await request, isFalse);
      expect(jsonDecode(credentials.values[_consentKey]!), {
        'skin:aileen': 'allowed',
      }, reason: 'the fenced prompt must not be persisted');

      expect(
        await consent.requireConsent('skin:aileen'),
        isTrue,
        reason:
            'a failed reset is not a global deny: the surviving '
            'decision still answers, and the caller must retry the reset',
      );
      expect(promptCount, 1);

      expect(await consent.requireConsent('api:laptop'), isTrue);
      expect(
        promptCount,
        2,
        reason: 'the caller is asked afresh once the fence is closed',
      );
      expect(jsonDecode(credentials.values[_consentKey]!), {
        'skin:aileen': 'allowed',
        'api:laptop': 'allowed',
      });
    });

    test('a stale prompt does not remove the fresh pending request', () async {
      final staleDecision = Completer<AccountConsentDecision?>();
      final freshDecision = Completer<AccountConsentDecision?>();
      var promptCount = 0;
      final consent = gate(
        prompt: (_) {
          promptCount++;
          return promptCount == 1 ? staleDecision.future : freshDecision.future;
        },
      );

      final staleRequest = consent.requireConsent('plugin:dye2.reaplugin');
      await pumpEventQueue();

      await store.reset();

      final freshRequest = consent.requireConsent('plugin:dye2.reaplugin');
      final coalescedRequest = consent.requireConsent('plugin:dye2.reaplugin');
      await pumpEventQueue();
      expect(promptCount, 2, reason: 'the new owner is asked once');

      staleDecision.complete(AccountConsentDecision.allowed);
      expect(await staleRequest, isFalse);

      final lateRequest = consent.requireConsent('plugin:dye2.reaplugin');
      await pumpEventQueue();
      expect(
        promptCount,
        2,
        reason: 'the stale cleanup must not drop the fresh pending request',
      );

      freshDecision.complete(AccountConsentDecision.allowed);
      expect(await Future.wait([freshRequest, coalescedRequest, lateRequest]), [
        isTrue,
        isTrue,
        isTrue,
      ]);
      expect(
        await store.read('plugin:dye2.reaplugin'),
        AccountConsentDecision.allowed,
      );
    });

    test('a request started after a reset is prompted afresh', () async {
      await store.write('api:laptop', AccountConsentDecision.denied);
      final consent = gate();

      await store.reset();

      expect(await consent.requireConsent('api:laptop'), isTrue);
      expect(prompts, ['API client "laptop"']);
      expect(await store.read('api:laptop'), AccountConsentDecision.allowed);
    });

    test(
      'a pending request from before a reset does not answer a later one',
      () async {
        final staleDecision = Completer<AccountConsentDecision?>();
        var promptCount = 0;
        final consent = gate(
          prompt: (_) {
            promptCount++;
            return promptCount == 1
                ? staleDecision.future
                : Future.value(AccountConsentDecision.allowed);
          },
        );

        final staleRequest = consent.requireConsent('plugin:dye2.reaplugin');
        await pumpEventQueue();

        await store.reset();

        final freshRequest = consent.requireConsent('plugin:dye2.reaplugin');
        await pumpEventQueue();
        expect(promptCount, 2, reason: 'the new owner must be asked again');

        staleDecision.complete(AccountConsentDecision.denied);
        expect(await freshRequest, isTrue);
        expect(await staleRequest, isFalse);
        expect(
          await store.read('plugin:dye2.reaplugin'),
          AccountConsentDecision.allowed,
          reason: 'the stale prompt must not overwrite the new decision',
        );
      },
    );
  });
}

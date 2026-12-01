import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/services/account/account_consent_gate.dart';
import 'package:reaprime/src/services/account/account_consent_store.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart'
    show CredentialStore;

class _CredentialStore implements CredentialStore {
  final Map<String, String> values = {};

  @override
  Future<String?> read({required String key}) async => values[key];

  @override
  Future<void> write({required String key, required String value}) async {
    values[key] = value;
  }

  @override
  Future<void> delete({required String key}) async {
    values.remove(key);
  }
}

const _consentKey = 'account_proxy_consent';

void main() {
  late _CredentialStore credentials;
  late AccountConsentStore store;
  late List<String> prompts;

  setUp(() {
    credentials = _CredentialStore();
    store = AccountConsentStore(credentialStore: credentials);
    prompts = [];
  });

  AccountConsentGate allowingGate(AccountConsentStore consentStore) =>
      AccountConsentGate(
        store: consentStore,
        prompt: (label) async {
          prompts.add(label);
          return AccountConsentDecision.allowed;
        },
      );

  test(
    'a provisioned owner leaves no decision or pending prompt behind',
    () async {
      credentials.values.addAll({
        _consentKey: jsonEncode({
          'skin:aileen': 'allowed',
          'plugin:shot-upload.reaplugin': 'allowed',
          'api:laptop': 'denied',
          'appLogUpload': 'allowed',
        }),
        'email': 'factory@example.com',
        'password': 'factory-password',
        'github_pat': 'pat-canary',
      });
      final pendingPrompt = Completer<AccountConsentDecision?>();
      final factoryGate = AccountConsentGate(
        store: store,
        prompt: (label) {
          prompts.add(label);
          return label == 'Plugin "dye2.reaplugin"'
              ? pendingPrompt.future
              : Future.value(AccountConsentDecision.allowed);
        },
      );
      factoryGate.registerCallerLabel('skin:aileen', 'Aileen');

      expect(await factoryGate.requireConsent('skin:aileen'), isTrue);
      expect(prompts, isEmpty, reason: 'the old owner answered this already');

      final staleRequest = factoryGate.requireConsent('plugin:dye2.reaplugin');
      await pumpEventQueue();
      expect(prompts, ['Plugin "dye2.reaplugin"']);

      await store.reset();

      expect(credentials.values, {
        'email': 'factory@example.com',
        'password': 'factory-password',
        'github_pat': 'pat-canary',
      });

      final newOwnerStore = AccountConsentStore(credentialStore: credentials);
      final newOwnerGate = allowingGate(newOwnerStore);
      newOwnerGate.registerCallerLabel('skin:aileen', 'Aileen');

      expect(await newOwnerStore.read('api:laptop'), isNull);
      expect(await newOwnerStore.read('appLogUpload'), isNull);
      expect(await newOwnerGate.requireConsent('skin:aileen'), isTrue);
      expect(prompts, [
        'Plugin "dye2.reaplugin"',
        'Aileen',
      ], reason: 'the new owner is asked afresh for the retained skin');
      expect(jsonDecode(credentials.values[_consentKey]!), {
        'skin:aileen': 'allowed',
      });

      pendingPrompt.complete(AccountConsentDecision.allowed);
      expect(await staleRequest, isFalse);
      expect(jsonDecode(credentials.values[_consentKey]!), {
        'skin:aileen': 'allowed',
      }, reason: 'the old owner prompt must not reach the new owner decision');
    },
  );

  test(
    'repeated resets stay clean and leave unrelated entries alone',
    () async {
      credentials.values['email'] = 'factory@example.com';
      final gate = allowingGate(store);
      await gate.requireConsent('api:laptop');

      await store.reset();
      await store.reset();

      expect(credentials.values, {'email': 'factory@example.com'});
      expect(await store.read('api:laptop'), isNull);

      expect(await gate.requireConsent('api:laptop'), isTrue);
      expect(prompts, ['API client "laptop"', 'API client "laptop"']);
      expect(await store.read('api:laptop'), AccountConsentDecision.allowed);
    },
  );
}

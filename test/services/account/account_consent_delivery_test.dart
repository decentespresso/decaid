import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/services/account/account_consent_gate.dart';
import 'package:reaprime/src/services/account/account_consent_store.dart';
import 'package:reaprime/src/services/account/decent_account_service.dart'
    show CredentialStore;

class _MemoryCredentials implements CredentialStore {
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

class _WriteRequest {
  final String key;
  final AccountConsentDecision decision;
  final int resetGeneration;
  final Completer<bool> completer = Completer<bool>();

  _WriteRequest(this.key, this.decision, this.resetGeneration);

  Future<bool> get future => completer.future;
}

class _MockConsentStore extends AccountConsentStore {
  _MockConsentStore() : super(credentialStore: _MemoryCredentials());

  final List<String> operations = [];
  final Map<String, AccountConsentDecision> decisions = {};
  final List<_WriteRequest> writes = [];

  final List<Completer<void>> _heldReads = [];
  Completer<void>? _nextReadGate;
  Completer<void> _writeRequested = Completer<void>();

  int _generation = 0;

  @override
  int get resetGeneration => _generation;

  Future<void> get writeRequested => _writeRequested.future;

  void armWriteRequest() => _writeRequested = Completer<void>();

  void holdNextRead() {
    final gate = Completer<void>();
    _nextReadGate = gate;
    _heldReads.add(gate);
  }

  void releaseHeldReads() {
    for (final gate in _heldReads) {
      if (!gate.isCompleted) gate.complete();
    }
    _heldReads.clear();
  }

  void settleWrite(_WriteRequest request) {
    final current = request.resetGeneration == _generation;
    if (current) decisions[request.key] = request.decision;
    request.completer.complete(current);
  }

  @override
  Future<AccountConsentDecision?> read(String key) async {
    operations.add('read:$key');
    final gate = _nextReadGate;
    _nextReadGate = null;
    final issued = decisions[key];
    if (gate != null) await gate.future;
    return issued;
  }

  @override
  Future<bool> writeIfCurrent(
    String key,
    AccountConsentDecision decision, {
    required int resetGeneration,
  }) {
    operations.add('writeIfCurrent:$key');
    final request = _WriteRequest(key, decision, resetGeneration);
    writes.add(request);
    if (!_writeRequested.isCompleted) _writeRequested.complete();
    return request.future;
  }

  @override
  Future<void> reset() {
    _generation++;
    decisions.clear();
    return Future<void>.value();
  }
}

void main() {
  late _MockConsentStore store;
  late List<String> prompts;

  setUp(() {
    store = _MockConsentStore();
    prompts = [];
  });

  AccountConsentGate gate({
    Future<AccountConsentDecision?> Function(String label)? prompt,
  }) => AccountConsentGate(
    store: store,
    prompt:
        prompt ??
        (label) async {
          prompts.add(label);
          return AccountConsentDecision.allowed;
        },
  );

  group('delivery fencing', () {
    test('a reset requested by one caller on completion denies the callers '
        'still awaiting', () async {
      store.holdNextRead();
      final consent = gate();

      final afterRead = consent.requireConsent('api:laptop');
      final initiating = consent.requireConsent('api:laptop');
      await store.writeRequested;
      final coalesced = consent.requireConsent('api:laptop');

      final revoke = initiating.then((allowed) async {
        if (allowed) await store.reset();
      });

      store.releaseHeldReads();
      store.settleWrite(store.writes.single);

      final results = await Future.wait([initiating, coalesced, afterRead]);
      await revoke;

      expect(
        results[0],
        isTrue,
        reason: 'INITIATING_ANSWERED_BEFORE_ITS_OWN_RESET',
      );
      expect(results[1], isFalse, reason: 'PENDING_DELIVERY_MUST_DENY');
      expect(
        results[2],
        isFalse,
        reason: 'PENDING_AFTER_READ_DELIVERY_MUST_DENY',
      );
      expect(
        store.resetGeneration,
        1,
        reason: 'the reset landed while the other callers were awaiting',
      );
      expect(prompts, [
        'API client "laptop"',
      ], reason: 'all three callers awaited one shared decision');
      expect(
        store.operations.where((op) => op.startsWith('writeIfCurrent')),
        hasLength(1),
        reason: 'no caller prompted or persisted a second decision',
      );
    });

    test('coalesced callers without a reset share one decision', () async {
      final consent = gate();

      final initiating = consent.requireConsent('api:laptop');
      store.holdNextRead();
      final afterRead = consent.requireConsent('api:laptop');
      await store.writeRequested;
      final coalesced = consent.requireConsent('api:laptop');

      final write = store.writes.single;
      store.releaseHeldReads();
      store.settleWrite(write);

      final results = await Future.wait([initiating, coalesced, afterRead]);

      expect(results, [isTrue, isTrue, isTrue]);
      expect(prompts, ['API client "laptop"']);
      expect(store.writes, hasLength(1));
      expect(
        store.decisions['api:laptop'],
        AccountConsentDecision.allowed,
        reason: 'the shared allow is persisted once',
      );
    });

    test('a caller after the reset is prompted afresh and allowed', () async {
      final consent = gate();

      final initiating = consent.requireConsent('api:laptop');
      await store.writeRequested;
      store.settleWrite(store.writes.single);
      expect(await initiating, isTrue);

      await store.reset();
      store.armWriteRequest();

      final fresh = consent.requireConsent('api:laptop');
      await store.writeRequested;
      store.settleWrite(store.writes.last);

      expect(await fresh, isTrue);
      expect(prompts, ['API client "laptop"', 'API client "laptop"']);
      expect(
        store.decisions['api:laptop'],
        AccountConsentDecision.allowed,
        reason: 'the fresh generation owns the new decision',
      );
    });

    test('a denied decision denies every coalesced caller', () async {
      final consent = gate(
        prompt: (label) async {
          prompts.add(label);
          return AccountConsentDecision.denied;
        },
      );

      store.holdNextRead();
      final afterRead = consent.requireConsent('api:laptop');
      final initiating = consent.requireConsent('api:laptop');
      await store.writeRequested;
      final coalesced = consent.requireConsent('api:laptop');

      final write = store.writes.single;
      store.releaseHeldReads();
      store.settleWrite(write);

      final results = await Future.wait([initiating, coalesced, afterRead]);

      expect(results, [isFalse, isFalse, isFalse]);
      expect(prompts, ['API client "laptop"']);
      expect(
        store.decisions['api:laptop'],
        AccountConsentDecision.denied,
        reason: 'the denial is remembered for the current generation',
      );
    });
  });
}

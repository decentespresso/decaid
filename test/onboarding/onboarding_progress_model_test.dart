import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_progress.dart';

import 'onboarding_progress_store_support.dart';

void main() {
  group('OnboardingProgressRecord', () {
    test('round-trips through its versioned JSON form', () {
      const record = OnboardingProgressRecord(
        currentStepId: 'login',
        completedStepIds: ['welcome'],
        skippedStepIds: ['shot-upload'],
        viewedStepIds: ['welcome', 'login'],
      );

      final decoded = OnboardingProgressRecord.decode(
        jsonEncode(record.toJson()),
      );

      expect(decoded, isNotNull);
      expect(decoded!.version, onboardingProgressVersion);
      expect(decoded.currentStepId, 'login');
      expect(decoded.completedStepIds, ['welcome']);
      expect(decoded.skippedStepIds, ['shot-upload']);
      expect(decoded.viewedStepIds, ['welcome', 'login']);
      expect(decoded.flowCompleted, isFalse);
    });

    test('stores no secrets, credentials or device identities', () {
      const record = OnboardingProgressRecord(
        currentStepId: 'scan',
        completedStepIds: ['welcome'],
      );

      final keys = record.toJson().keys.toSet();

      expect(keys, {
        'version',
        'currentStepId',
        'completed',
        'skipped',
        'viewed',
        'flowCompleted',
      });
    });

    test('decodes missing or corrupt values conservatively', () {
      expect(OnboardingProgressRecord.decode(null), isNull);
      expect(OnboardingProgressRecord.decode(''), isNull);
      expect(OnboardingProgressRecord.decode('not json'), isNull);
      expect(OnboardingProgressRecord.decode('[]'), isNull);
      expect(OnboardingProgressRecord.decode('{"version":1}'), isNotNull);
      expect(
        OnboardingProgressRecord.decode('{"completed":["welcome"]}'),
        isNull,
      );
      expect(
        OnboardingProgressRecord.decode('{"version":1,"completed":"welcome"}'),
        isNull,
        reason: 'a wrongly typed field must not be guessed',
      );
    });

    test('rejects an unsupported schema version', () {
      final raw = jsonEncode({
        'version': onboardingProgressVersion + 1,
        'currentStepId': 'scan',
        'completed': <String>[],
        'skipped': <String>[],
        'viewed': <String>[],
        'flowCompleted': false,
      });

      expect(OnboardingProgressRecord.decode(raw), isNull);
    });

    test('reconcile drops removed step ids and keeps known ones', () {
      const record = OnboardingProgressRecord(
        currentStepId: 'retired-step',
        completedStepIds: ['welcome', 'retired-step'],
        skippedStepIds: ['also-retired'],
        viewedStepIds: ['welcome'],
      );

      final reconciled = record.reconcile(['welcome', 'login', 'scan']);

      expect(reconciled.currentStepId, isNull);
      expect(reconciled.completedStepIds, ['welcome']);
      expect(reconciled.skippedStepIds, isEmpty);
      expect(reconciled.viewedStepIds, ['welcome']);
      expect(reconciled.version, onboardingProgressVersion);
    });

    test('reconcile keeps a still-registered current step', () {
      const record = OnboardingProgressRecord(currentStepId: 'login');

      expect(record.reconcile(['welcome', 'login']).currentStepId, 'login');
    });

    test('reconcile ignores blank and duplicate ids', () {
      const record = OnboardingProgressRecord(
        completedStepIds: ['welcome', 'welcome', ''],
      );

      expect(record.reconcile(['welcome']).completedStepIds, ['welcome']);
    });
  });

  group('InMemoryOnboardingProgressStore', () {
    test('reports writes and survives a load', () async {
      final store = InMemoryOnboardingProgressStore();
      expect(await store.load(), isNull);

      await store.save(const OnboardingProgressRecord(currentStepId: 'scan'));

      expect((await store.load())!.currentStepId, 'scan');
      expect(store.saves, 1);
    });

    test('can fail writes without losing the stored record', () async {
      final store = InMemoryOnboardingProgressStore()..failWrites = true;

      await expectLater(
        store.save(const OnboardingProgressRecord(currentStepId: 'login')),
        throwsA(isA<StateError>()),
      );
      store.failWrites = false;

      expect(store.failedSaves, 1);
      expect(await store.load(), isNull);

      await store.save(const OnboardingProgressRecord(currentStepId: 'scan'));
      expect((await store.load())!.currentStepId, 'scan');
    });

    test('clear removes the stored record', () async {
      final store = InMemoryOnboardingProgressStore();
      await store.save(const OnboardingProgressRecord(currentStepId: 'scan'));

      await store.clear();

      expect(await store.load(), isNull);
      expect(store.clears, 1);
    });
  });
}

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_controller.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_progress.dart';

import 'onboarding_progress_store_support.dart';

class _FlowStep {
  _FlowStep(
    this.id, {
    this.show = true,
    this.throws = false,
    this.isRequired = true,
    this.navigation = OnboardingStepNavigation.revisitSafe,
    this.completion = OnboardingStepCompletion.once,
    this.readiness = const <OnboardingReadiness>{},
    this.grants = const <OnboardingReadiness>{},
    this.prerequisites = const <String>{},
  });

  final String id;
  bool show;
  bool throws;
  final bool isRequired;
  final OnboardingStepNavigation navigation;
  final OnboardingStepCompletion completion;
  final Set<OnboardingReadiness> readiness;
  final Set<OnboardingReadiness> grants;
  final Set<String> prerequisites;
}

class _Harness {
  _Harness(
    List<_FlowStep> definitions, {
    this.store,
    this.onEntered,
    this.onComplete,
    this.readinessGate,
  }) : steps = definitions,
       controller = OnboardingController(
         steps: [
           for (final definition in definitions)
             OnboardingStep(
               id: definition.id,
               shouldShow: () async {
                 if (definition.throws) {
                   throw StateError('${definition.id} predicate failed');
                 }
                 return definition.show;
               },
               builder: (_) => SizedBox(key: ValueKey(definition.id)),
               isRequired: definition.isRequired,
               navigation: definition.navigation,
               completion: definition.completion,
               readiness: definition.readiness,
               grants: definition.grants,
               prerequisites: definition.prerequisites,
             ),
         ],
         progressStore: store,
         onCompleteHandler: onComplete,
         readinessGate: readinessGate,
         onStepEntered: (step) => onEntered?.call(step.id),
       );

  final List<_FlowStep> steps;
  final InMemoryOnboardingProgressStore? store;
  final void Function(String stepId)? onEntered;
  final Future<void> Function()? onComplete;
  final OnboardingReadinessGate? readinessGate;
  final OnboardingController controller;

  Future<void> initialize() => controller.initialize();

  Future<void> advance() async {
    controller.advance();
    await controller.whenIdle;
  }

  Future<void> back() async {
    controller.back();
    await controller.whenIdle;
  }

  void dispose() => controller.dispose();
}

void main() {
  group('back and revisit', () {
    test('back skips side-effect-only stages', () async {
      final entered = <String>[];
      final harness = _Harness([
        _FlowStep('welcome'),
        _FlowStep(
          'permissions',
          navigation: OnboardingStepNavigation.sideEffectOnly,
          completion: OnboardingStepCompletion.always,
        ),
        _FlowStep(
          'initialization',
          navigation: OnboardingStepNavigation.sideEffectOnly,
          completion: OnboardingStepCompletion.always,
          grants: {OnboardingReadiness.appStartup},
        ),
        _FlowStep(
          'scan',
          navigation: OnboardingStepNavigation.sideEffectOnly,
          completion: OnboardingStepCompletion.always,
          readiness: {OnboardingReadiness.appStartup},
          prerequisites: {'initialization'},
        ),
      ], onEntered: entered.add);

      await harness.initialize();
      expect(harness.controller.currentStep.id, 'welcome');
      await harness.advance();
      await harness.advance();
      await harness.advance();
      expect(harness.controller.currentStep.id, 'scan');
      expect(entered, ['welcome', 'permissions', 'initialization', 'scan']);

      expect(harness.controller.canGoBack, isTrue);
      await harness.back();

      expect(
        harness.controller.currentStep.id,
        'welcome',
        reason: 'permissions, initialization and scan are side-effect only',
      );
      expect(entered, [
        'welcome',
        'permissions',
        'initialization',
        'scan',
        'welcome',
      ], reason: 'no side-effect stage is re-entered by back');
      harness.dispose();
    });

    test(
      'back is unavailable on the first step and never moves backwards',
      () async {
        final harness = _Harness([_FlowStep('welcome'), _FlowStep('login')]);
        await harness.initialize();

        expect(harness.controller.canGoBack, isFalse);
        await harness.back();

        expect(harness.controller.currentStep.id, 'welcome');
        harness.dispose();
      },
    );

    test('goToStepId revisits a visited safe step only', () async {
      final harness = _Harness([
        _FlowStep('welcome'),
        _FlowStep('login'),
        _FlowStep('shot-upload'),
      ]);
      await harness.initialize();
      await harness.advance();
      await harness.advance();

      expect(harness.controller.canGoToStepId('welcome'), isTrue);
      harness.controller.goToStepId('welcome');
      await harness.controller.whenIdle;
      expect(harness.controller.currentStep.id, 'welcome');

      expect(
        harness.controller.canGoToStepId('shot-upload'),
        isTrue,
        reason: 'it was visited on the way here',
      );
      harness.dispose();
    });

    test('goToStepId refuses an unvisited or side-effect-only step', () async {
      final entered = <String>[];
      final harness = _Harness([
        _FlowStep('welcome'),
        _FlowStep(
          'permissions',
          navigation: OnboardingStepNavigation.sideEffectOnly,
        ),
        _FlowStep('scan'),
      ], onEntered: entered.add);
      await harness.initialize();
      await harness.advance();
      await harness.advance();

      expect(harness.controller.canGoToStepId('permissions'), isFalse);
      harness.controller.goToStepId('permissions');
      await harness.controller.whenIdle;

      expect(harness.controller.currentStep.id, 'scan');
      expect(entered.where((id) => id == 'permissions'), hasLength(1));
      harness.dispose();
    });

    test(
      'back then forward does not re-run completed side-effect stages',
      () async {
        final entries = <String>[];
        final harness = _Harness([
          _FlowStep('welcome'),
          _FlowStep(
            'permissions',
            navigation: OnboardingStepNavigation.sideEffectOnly,
            completion: OnboardingStepCompletion.always,
          ),
          _FlowStep(
            'initialization',
            navigation: OnboardingStepNavigation.sideEffectOnly,
            completion: OnboardingStepCompletion.always,
            grants: {OnboardingReadiness.appStartup},
          ),
          _FlowStep(
            'import',
            navigation: OnboardingStepNavigation.sideEffectOnly,
          ),
          _FlowStep(
            'scan',
            navigation: OnboardingStepNavigation.sideEffectOnly,
            completion: OnboardingStepCompletion.always,
            readiness: {OnboardingReadiness.appStartup},
            prerequisites: {'initialization'},
          ),
          _FlowStep('finale'),
        ], onEntered: entries.add);

        await harness.initialize();
        for (var i = 0; i < 5; i++) {
          await harness.advance();
        }
        expect(harness.controller.currentStep.id, 'finale');
        expect(entries, [
          'welcome',
          'permissions',
          'initialization',
          'import',
          'scan',
          'finale',
        ]);

        harness.controller.goToStepId('welcome');
        await harness.controller.whenIdle;
        expect(harness.controller.currentStep.id, 'welcome');

        await harness.advance();

        expect(harness.controller.currentStep.id, 'finale');
        for (final id in ['permissions', 'initialization', 'import', 'scan']) {
          expect(
            entries.where((entry) => entry == id),
            hasLength(1),
            reason: '$id already ran in this session',
          );
        }
        harness.dispose();
      },
    );

    test(
      'a new root still re-enters the required side-effect stages',
      () async {
        final store = InMemoryOnboardingProgressStore();
        List<_FlowStep> flow() => [
          _FlowStep('welcome'),
          _FlowStep(
            'permissions',
            navigation: OnboardingStepNavigation.sideEffectOnly,
            completion: OnboardingStepCompletion.always,
          ),
          _FlowStep(
            'initialization',
            navigation: OnboardingStepNavigation.sideEffectOnly,
            completion: OnboardingStepCompletion.always,
            grants: {OnboardingReadiness.appStartup},
          ),
          _FlowStep(
            'scan',
            navigation: OnboardingStepNavigation.sideEffectOnly,
          ),
        ];

        final first = _Harness(flow(), store: store);
        await first.initialize();
        for (var i = 0; i < 3; i++) {
          await first.advance();
        }
        expect(first.controller.currentStep.id, 'scan');
        first.dispose();

        final entries = <String>[];
        final second = _Harness(flow(), store: store, onEntered: entries.add);
        await second.initialize();

        expect(second.controller.currentStep.id, 'permissions');
        expect(entries, ['permissions']);
        second.dispose();
      },
    );
  });

  group('statuses and skipping', () {
    test(
      'distinguishes eligible, viewed, completed, skipped and hidden',
      () async {
        final harness = _Harness([
          _FlowStep('welcome'),
          _FlowStep('shot-upload', isRequired: false),
          _FlowStep('scan', show: false),
        ]);
        await harness.initialize();

        expect(
          harness.controller.statusOf('welcome'),
          OnboardingStepStatus.viewed,
        );
        expect(
          harness.controller.statusOf('shot-upload'),
          OnboardingStepStatus.eligible,
        );
        expect(
          harness.controller.statusOf('scan'),
          OnboardingStepStatus.hidden,
        );

        await harness.advance();
        expect(
          harness.controller.statusOf('welcome'),
          OnboardingStepStatus.completed,
        );

        harness.controller.skipCurrent();
        await harness.controller.whenIdle;
        expect(
          harness.controller.statusOf('shot-upload'),
          OnboardingStepStatus.skipped,
          reason: 'skipping is not completing its side effect',
        );
        expect(
          harness.controller.completedStepIds,
          isNot(contains('shot-upload')),
        );
        harness.dispose();
      },
    );

    test('a required step cannot be skipped', () async {
      final harness = _Harness([_FlowStep('welcome'), _FlowStep('scan')]);
      await harness.initialize();

      harness.controller.skipCurrent();
      await harness.controller.whenIdle;

      expect(harness.controller.currentStep.id, 'welcome');
      expect(harness.controller.skippedStepIds, isEmpty);
      harness.dispose();
    });

    test('a skipped presentation step is not reopened after restart', () async {
      final store = InMemoryOnboardingProgressStore();
      final first = _Harness([
        _FlowStep('welcome'),
        _FlowStep('shot-upload', isRequired: false),
        _FlowStep('scan'),
      ], store: store);
      await first.initialize();
      await first.advance();
      first.controller.skipCurrent();
      await first.controller.whenIdle;
      expect(first.controller.currentStep.id, 'scan');
      first.dispose();

      final second = _Harness([
        _FlowStep('welcome'),
        _FlowStep('shot-upload', isRequired: false),
        _FlowStep('scan'),
      ], store: store);
      await second.initialize();

      expect(second.controller.currentStep.id, 'scan');
      second.dispose();
    });
  });

  group('conditional eligibility', () {
    test(
      'a step that becomes ineligible is skipped without restarting',
      () async {
        final login = _FlowStep('login');
        final upload = _FlowStep('shot-upload');
        final scan = _FlowStep('scan');
        final entered = <String>[];
        final harness = _Harness([
          _FlowStep('welcome'),
          login,
          upload,
          scan,
        ], onEntered: entered.add);

        await harness.initialize();
        await harness.advance();
        expect(harness.controller.currentStep.id, 'login');

        login.show = false;
        upload.show = false;
        await harness.advance();

        expect(harness.controller.currentStep.id, 'scan');
        expect(
          harness.controller.statusOf('login'),
          OnboardingStepStatus.hidden,
        );
        expect(
          harness.controller.statusOf('shot-upload'),
          OnboardingStepStatus.hidden,
        );
        expect(entered, isNot(contains('shot-upload')));
        harness.dispose();
      },
    );

    test('a step that becomes eligible after login is entered', () async {
      final upload = _FlowStep('shot-upload', show: false);
      final harness = _Harness([_FlowStep('login'), upload, _FlowStep('scan')]);

      await harness.initialize();
      expect(harness.controller.activeStepIds, ['login', 'scan']);

      upload.show = true;
      await harness.advance();

      expect(harness.controller.currentStep.id, 'shot-upload');
      expect(
        harness.controller.statusOf('shot-upload'),
        OnboardingStepStatus.viewed,
      );
      harness.dispose();
    });

    test('the active set is re-evaluated on back navigation too', () async {
      final upload = _FlowStep('shot-upload', show: false);
      final harness = _Harness([
        _FlowStep('welcome'),
        _FlowStep('login'),
        upload,
        _FlowStep('scan'),
      ]);
      await harness.initialize();
      await harness.advance();
      await harness.advance();
      expect(harness.controller.currentStep.id, 'scan');

      upload.show = true;
      await harness.back();
      expect(harness.controller.currentStep.id, 'login');

      await harness.advance();
      expect(
        harness.controller.currentStep.id,
        'shot-upload',
        reason: 'the newly eligible step is picked up without a restart',
      );
      harness.dispose();
    });
  });

  group('readiness', () {
    test('a step whose readiness is unmet is blocked, then entered', () async {
      var ready = false;
      final entered = <String>[];
      final harness = _Harness(
        [
          _FlowStep(
            'initialization',
            navigation: OnboardingStepNavigation.sideEffectOnly,
            completion: OnboardingStepCompletion.always,
            grants: {OnboardingReadiness.appStartup},
          ),
          _FlowStep(
            'scan',
            navigation: OnboardingStepNavigation.sideEffectOnly,
            completion: OnboardingStepCompletion.always,
            readiness: {OnboardingReadiness.appStartup},
          ),
        ],
        onEntered: entered.add,
        readinessGate: (_) async => ready,
      );

      await harness.initialize();
      await harness.advance();

      expect(harness.controller.currentStep.id, 'initialization');
      expect(harness.controller.blockedStepId, 'scan');
      expect(harness.controller.statusOf('scan'), OnboardingStepStatus.blocked);
      expect(entered, isNot(contains('scan')));

      ready = true;
      await harness.advance();

      expect(harness.controller.currentStep.id, 'scan');
      expect(harness.controller.blockedStepId, isNull);
      expect(entered, contains('scan'));
      harness.dispose();
    });
  });

  group('terminal completion', () {
    test('an empty active flow completes exactly once', () async {
      var completions = 0;
      final harness = _Harness([
        _FlowStep('welcome', show: false),
        _FlowStep('scan', show: false),
      ], onComplete: () async => completions++);
      final completions$ = <bool>[];
      harness.controller.completedStream.listen(completions$.add);

      await harness.initialize();
      await harness.controller.whenIdle;
      await Future<void>.value();

      expect(completions, 1);
      expect(completions$, [true]);
      expect(harness.controller.isCompleted, isTrue);

      harness.controller.advance();
      await harness.controller.whenIdle;
      expect(completions, 1, reason: 'completion is published only once');
      harness.dispose();
    });

    test('the last advance records completion before publishing it', () async {
      final events = <String>[];
      final harness = _Harness(
        [_FlowStep('scan')],
        onComplete: () async {
          events.add('persisted');
        },
      );
      harness.controller.completedStream.listen((_) => events.add('published'));

      await harness.initialize();
      await harness.advance();
      await Future<void>.value();

      expect(events, ['persisted', 'published']);
      harness.dispose();
    });

    test(
      'a failed completion save is not published and can be retried',
      () async {
        var attempts = 0;
        final events = <bool>[];
        final harness = _Harness(
          [_FlowStep('scan')],
          onComplete: () async {
            attempts++;
            if (attempts == 1) {
              throw StateError('simulated settings write failure');
            }
          },
        );
        harness.controller.completedStream.listen(events.add);

        await harness.initialize();
        await harness.advance();
        await Future<void>.value();

        expect(events, isEmpty);
        expect(harness.controller.isCompleted, isFalse);
        expect(harness.controller.progressError, isA<StateError>());

        await harness.controller.retryCompletion();
        await Future<void>.value();

        expect(attempts, 2);
        expect(events, [true]);
        expect(harness.controller.isCompleted, isTrue);
        harness.dispose();
      },
    );
  });

  group('stale and duplicate transitions', () {
    test(
      'a second advance during an in-flight transition is ignored',
      () async {
        final gate = Completer<void>();
        var loginEntries = 0;
        final controller = OnboardingController(
          steps: [
            OnboardingStep(
              id: 'welcome',
              shouldShow: () async => true,
              builder: (_) => const SizedBox(),
            ),
            OnboardingStep(
              id: 'login',
              shouldShow: () async => true,
              builder: (_) => const SizedBox(),
            ),
            OnboardingStep(
              id: 'scan',
              shouldShow: () async => true,
              builder: (_) => const SizedBox(),
            ),
          ],
          onStepEntered: (step) {
            if (step.id != 'login') return null;
            loginEntries++;
            return gate.future;
          },
        );
        await controller.initialize();

        controller.advance();
        controller.advance();
        gate.complete();
        await controller.whenIdle;
        await Future<void>.value();

        expect(loginEntries, 1);
        expect(controller.currentStep.id, 'login');
        controller.dispose();
      },
    );

    test(
      'a late result from an earlier visit cannot advance a newer one',
      () async {
        final controller = OnboardingController(
          steps: [
            OnboardingStep(
              id: 'welcome',
              shouldShow: () async => true,
              builder: (_) => const SizedBox(),
            ),
            OnboardingStep(
              id: 'login',
              shouldShow: () async => true,
              builder: (_) => const SizedBox(),
            ),
            OnboardingStep(
              id: 'scan',
              shouldShow: () async => true,
              builder: (_) => const SizedBox(),
            ),
          ],
        );
        await controller.initialize();
        controller.advance();
        await controller.whenIdle;
        final firstVisit = controller.currentVisit;
        expect(controller.currentStep.id, 'login');

        controller.back();
        await controller.whenIdle;
        expect(controller.currentStep.id, 'welcome');
        controller.advance();
        await controller.whenIdle;
        expect(controller.currentStep.id, 'login');

        final secondVisit = controller.currentVisit;
        expect(secondVisit, isNot(firstVisit));

        controller.advance(visit: firstVisit);
        await controller.whenIdle;
        expect(
          controller.currentStep.id,
          'login',
          reason: 'the superseded visit must not advance the newer one',
        );

        controller.advance(visit: secondVisit);
        await controller.whenIdle;
        expect(controller.currentStep.id, 'scan');
        controller.dispose();
      },
    );

    test('a visit from a different step is ignored', () async {
      final controller = OnboardingController(
        steps: [
          OnboardingStep(
            id: 'welcome',
            shouldShow: () async => true,
            builder: (_) => const SizedBox(),
          ),
          OnboardingStep(
            id: 'scan',
            shouldShow: () async => true,
            builder: (_) => const SizedBox(),
          ),
        ],
      );
      await controller.initialize();
      final welcomeVisit = controller.currentVisit;
      controller.advance();
      await controller.whenIdle;

      controller.advance(visit: welcomeVisit);
      await controller.whenIdle;

      expect(controller.currentStep.id, 'scan');
      controller.dispose();
    });

    test('a disposed controller ignores later transitions', () async {
      var completions = 0;
      final controller = OnboardingController(
        steps: [
          OnboardingStep(
            id: 'scan',
            shouldShow: () async => true,
            builder: (_) => const SizedBox(),
          ),
        ],
        onCompleteHandler: () async => completions++,
      );
      await controller.initialize();
      final visit = controller.currentVisit;
      controller.dispose();

      controller.advance(visit: visit);
      controller.advance();
      await controller.whenIdle;
      await Future<void>.value();

      expect(completions, 0);
    });
  });

  group('persistence', () {
    test(
      'a failed position save keeps the old step and stays retryable',
      () async {
        final store = InMemoryOnboardingProgressStore();
        final entered = <String>[];
        final harness = _Harness(
          [_FlowStep('welcome'), _FlowStep('scan')],
          store: store,
          onEntered: entered.add,
        );
        await harness.initialize();
        expect(harness.controller.currentStep.id, 'welcome');

        store.failWrites = true;
        await harness.advance();

        expect(harness.controller.currentStep.id, 'welcome');
        expect(harness.controller.progressError, isA<StateError>());
        expect(entered, ['welcome']);

        store.failWrites = false;
        await harness.advance();

        expect(harness.controller.currentStep.id, 'scan');
        expect(harness.controller.progressError, isNull);
        expect((await store.load())!.currentStepId, 'scan');
        harness.dispose();
      },
    );

    test('only the published position is stored', () async {
      final store = InMemoryOnboardingProgressStore();
      final harness = _Harness([
        _FlowStep('welcome'),
        _FlowStep('login'),
        _FlowStep('scan'),
      ], store: store);
      await harness.initialize();
      expect(
        await store.load(),
        isNull,
        reason: 'the entry position is derived',
      );

      await harness.advance();

      final stored = await store.load();
      expect(stored!.currentStepId, 'login');
      expect(stored.completedStepIds, ['welcome']);
      expect(stored.flowCompleted, isFalse);
      harness.dispose();
    });

    test('repeated completion retries publish once', () async {
      final store = InMemoryOnboardingProgressStore();
      var completions = 0;
      final published = <bool>[];
      final harness = _Harness(
        [_FlowStep('scan')],
        store: store,
        onComplete: () async => completions++,
      );
      harness.controller.completedStream.listen(published.add);
      await harness.initialize();

      store.failWrites = true;
      await harness.advance();
      await Future<void>.value();
      expect(harness.controller.isCompleted, isFalse);

      store.failWrites = false;
      await harness.controller.retryCompletion();
      await harness.controller.retryCompletion();
      await Future<void>.value();

      expect(completions, 1);
      expect(published, [true]);
      expect(harness.controller.isCompleted, isTrue);
      harness.dispose();
    });

    test('completion is stored before it is published', () async {
      final store = InMemoryOnboardingProgressStore();
      final harness = _Harness([_FlowStep('scan')], store: store);
      await harness.initialize();

      await harness.advance();
      await Future<void>.value();

      expect((await store.load())!.flowCompleted, isTrue);
      expect(harness.controller.isCompleted, isTrue);
      harness.dispose();
    });

    test('a failed completion progress write is retryable', () async {
      final store = InMemoryOnboardingProgressStore();
      final harness = _Harness([_FlowStep('scan')], store: store);
      await harness.initialize();

      store.failWrites = true;
      await harness.advance();
      await Future<void>.value();
      expect(harness.controller.isCompleted, isFalse);

      store.failWrites = false;
      await harness.controller.retryCompletion();
      await Future<void>.value();
      expect(harness.controller.isCompleted, isTrue);
      harness.dispose();
    });
  });

  group('resume', () {
    test('an interrupted first run resumes at the stored step', () async {
      final store = InMemoryOnboardingProgressStore();
      final first = _Harness([
        _FlowStep('welcome'),
        _FlowStep('login'),
        _FlowStep('scan'),
      ], store: store);
      await first.initialize();
      await first.advance();
      await first.advance();
      expect(first.controller.currentStep.id, 'scan');
      first.dispose();

      final second = _Harness([
        _FlowStep('welcome'),
        _FlowStep('login'),
        _FlowStep('scan'),
      ], store: store);
      await second.initialize();

      expect(second.controller.currentStep.id, 'scan');
      expect(
        second.controller.completedStepIds,
        containsAll(['welcome', 'login']),
      );
      second.dispose();
    });

    test('a reordered flow still resumes on the stored id', () async {
      final store = InMemoryOnboardingProgressStore();
      await store.save(
        const OnboardingProgressRecord(
          currentStepId: 'login',
          completedStepIds: ['welcome'],
        ),
      );

      final harness = _Harness([
        _FlowStep('welcome'),
        _FlowStep('shot-upload'),
        _FlowStep('login'),
        _FlowStep('scan'),
      ], store: store);
      await harness.initialize();

      expect(harness.controller.currentStep.id, 'login');
      harness.dispose();
    });

    test('a removed step does not strand progress', () async {
      final store = InMemoryOnboardingProgressStore();
      await store.save(
        const OnboardingProgressRecord(
          currentStepId: 'retired',
          completedStepIds: ['welcome', 'retired'],
          skippedStepIds: ['also-retired'],
        ),
      );

      final harness = _Harness([
        _FlowStep('welcome'),
        _FlowStep('login'),
      ], store: store);
      await harness.initialize();

      expect(
        harness.controller.currentStep.id,
        'login',
        reason: 'welcome is completed, so the first open step is login',
      );
      expect(harness.controller.skippedStepIds, isEmpty);
      harness.dispose();
    });

    test('a stored position is kept when an earlier step is added', () async {
      final store = InMemoryOnboardingProgressStore();
      await store.save(const OnboardingProgressRecord(currentStepId: 'login'));

      final harness = _Harness([
        _FlowStep('welcome'),
        _FlowStep('login'),
      ], store: store);
      await harness.initialize();

      expect(harness.controller.currentStep.id, 'login');
      harness.dispose();
    });

    test('explicitly completed steps are not reopened', () async {
      final store = InMemoryOnboardingProgressStore();
      await store.save(
        const OnboardingProgressRecord(
          completedStepIds: ['welcome'],
          skippedStepIds: ['shot-upload'],
        ),
      );

      final harness = _Harness([
        _FlowStep('welcome'),
        _FlowStep('shot-upload', isRequired: false),
        _FlowStep('scan'),
      ], store: store);
      await harness.initialize();

      expect(harness.controller.currentStep.id, 'scan');
      harness.dispose();
    });

    test('readiness stages are re-entered before the stored stage', () async {
      final store = InMemoryOnboardingProgressStore();
      await store.save(
        const OnboardingProgressRecord(
          currentStepId: 'scan',
          completedStepIds: [
            'welcome',
            'permissions',
            'initialization',
            'scan',
          ],
          flowCompleted: true,
        ),
      );

      final entries = <String>[];
      final harness = _Harness(
        [
          _FlowStep('welcome'),
          _FlowStep(
            'initialization',
            navigation: OnboardingStepNavigation.sideEffectOnly,
            completion: OnboardingStepCompletion.always,
            grants: {OnboardingReadiness.appStartup},
          ),
          _FlowStep(
            'scan',
            navigation: OnboardingStepNavigation.sideEffectOnly,
            completion: OnboardingStepCompletion.always,
            readiness: {OnboardingReadiness.appStartup},
          ),
        ],
        store: store,
        onEntered: entries.add,
      );
      await harness.initialize();

      expect(
        harness.controller.currentStep.id,
        'initialization',
        reason: 'the readiness stage runs before the stored connection stage',
      );
      expect(entries, ['initialization']);

      await harness.advance();
      expect(harness.controller.currentStep.id, 'scan');
      harness.dispose();
    });

    test('a restart re-enters a now-required permission stage before the stored step', () async {
      final store = InMemoryOnboardingProgressStore();
      await store.save(
        const OnboardingProgressRecord(
          currentStepId: 'scan',
          completedStepIds: ['welcome', 'login', 'import', 'scan'],
        ),
      );

      final entries = <String>[];
      final harness = _Harness(
        [
          _FlowStep('welcome'),
          _FlowStep('login'),
          _FlowStep(
            'permissions',
            navigation: OnboardingStepNavigation.sideEffectOnly,
            completion: OnboardingStepCompletion.always,
          ),
          _FlowStep(
            'initialization',
            navigation: OnboardingStepNavigation.sideEffectOnly,
            completion: OnboardingStepCompletion.always,
            grants: {OnboardingReadiness.appStartup},
          ),
          _FlowStep(
            'import',
            navigation: OnboardingStepNavigation.sideEffectOnly,
            readiness: {OnboardingReadiness.appStartup},
            prerequisites: {'initialization'},
          ),
          _FlowStep(
            'scan',
            navigation: OnboardingStepNavigation.sideEffectOnly,
            completion: OnboardingStepCompletion.always,
            readiness: {OnboardingReadiness.appStartup},
            prerequisites: {'initialization'},
          ),
        ],
        store: store,
        onEntered: entries.add,
      );
      await harness.initialize();

      expect(harness.controller.currentStep.id, 'permissions');
      expect(entries, [
        'permissions',
      ], reason: 'startup must not run before the permission stage');

      await harness.advance();
      expect(harness.controller.currentStep.id, 'initialization');
      await harness.advance();
      expect(
        harness.controller.currentStep.id,
        'scan',
        reason: 'the completed import stage is not reopened',
      );
      expect(entries, ['permissions', 'initialization', 'scan']);
      harness.dispose();
    });

    test(
      'a resumed consumer re-enters the stage that grants its readiness',
      () async {
        final store = InMemoryOnboardingProgressStore();
        await store.save(
          const OnboardingProgressRecord(
            currentStepId: 'consumer',
            completedStepIds: ['setup'],
          ),
        );

        var ready = false;
        final harness = _Harness(
          [
            _FlowStep('setup', grants: {OnboardingReadiness.appStartup}),
            _FlowStep('consumer', readiness: {OnboardingReadiness.appStartup}),
          ],
          store: store,
          readinessGate: (_) async => ready,
        );
        await harness.initialize();

        expect(harness.controller.currentStep.id, 'setup');
        expect(harness.controller.blockedStepId, isNull);

        ready = true;
        await harness.advance();

        expect(harness.controller.currentStep.id, 'consumer');
        harness.dispose();
      },
    );

    test(
      'a resumed consumer without a live provider is recoverable, not entered',
      () async {
        final store = InMemoryOnboardingProgressStore();
        await store.save(
          const OnboardingProgressRecord(currentStepId: 'consumer'),
        );

        var ready = false;
        final harness = _Harness(
          [
            _FlowStep(
              'setup',
              show: false,
              grants: {OnboardingReadiness.appStartup},
            ),
            _FlowStep('consumer', readiness: {OnboardingReadiness.appStartup}),
          ],
          store: store,
          readinessGate: (_) async => ready,
        );
        await harness.initialize();

        expect(harness.controller.currentStepId, isNull);
        expect(harness.controller.failedStepId, 'consumer');
        expect(harness.controller.hasRecoverableError, isTrue);

        ready = true;
        await harness.controller.retry();

        expect(harness.controller.currentStep.id, 'consumer');
        expect(harness.controller.hasRecoverableError, isFalse);
        harness.dispose();
      },
    );
  });

  group('terminal transitions', () {
    test('skipping the last optional step completes durably', () async {
      final store = InMemoryOnboardingProgressStore();
      var completions = 0;
      final harness = _Harness(
        [_FlowStep('welcome'), _FlowStep('tutorial', isRequired: false)],
        store: store,
        onComplete: () async => completions++,
      );
      await harness.initialize();
      await harness.advance();
      expect(harness.controller.currentStep.id, 'tutorial');

      harness.controller.skipCurrent();
      await harness.controller.whenIdle;
      await Future<void>.value();

      expect(completions, 1);
      expect(harness.controller.isCompleted, isTrue);
      final stored = (await store.load())!;
      expect(stored.flowCompleted, isTrue);
      expect(stored.skippedStepIds, ['tutorial']);
      expect(stored.completedStepIds, ['welcome']);
      harness.dispose();
    });

    test('a failed terminal save does not publish the skip', () async {
      final store = InMemoryOnboardingProgressStore();
      final harness = _Harness([
        _FlowStep('welcome'),
        _FlowStep('tutorial', isRequired: false),
      ], store: store);
      await harness.initialize();
      await harness.advance();

      store.failWrites = true;
      harness.controller.skipCurrent();
      await harness.controller.whenIdle;

      expect(harness.controller.isCompleted, isFalse);
      expect(harness.controller.skippedStepIds, isEmpty);
      expect(harness.controller.currentStep.id, 'tutorial');
      expect(harness.controller.progressError, isA<StateError>());
      expect(harness.controller.hasRecoverableError, isTrue);

      store.failWrites = false;
      await harness.controller.retry();

      expect(harness.controller.isCompleted, isTrue);
      expect(harness.controller.skippedStepIds, ['tutorial']);
      expect((await store.load())!.skippedStepIds, ['tutorial']);
      harness.dispose();
    });

    test('a last step that becomes hidden completes the flow', () async {
      var completions = 0;
      final last = _FlowStep('scan');
      final harness = _Harness([
        _FlowStep('welcome'),
        last,
      ], onComplete: () async => completions++);
      await harness.initialize();
      await harness.advance();
      expect(harness.controller.currentStep.id, 'scan');

      last.show = false;
      await harness.advance();

      expect(completions, 1);
      expect(harness.controller.isCompleted, isTrue);
      harness.dispose();
    });

    test('the terminal record includes the last completed step', () async {
      final store = InMemoryOnboardingProgressStore();
      final harness = _Harness([
        _FlowStep('welcome'),
        _FlowStep('scan'),
      ], store: store);
      await harness.initialize();
      await harness.advance();
      await harness.advance();
      await Future<void>.value();

      final stored = (await store.load())!;
      expect(stored.flowCompleted, isTrue);
      expect(stored.completedStepIds, containsAll(['welcome', 'scan']));
      harness.dispose();
    });
  });

  group('recoverable flow errors', () {
    test(
      'a failing required predicate blocks startup and completion',
      () async {
        var completions = 0;
        final entries = <String>[];
        final permissions = _FlowStep('permissions', throws: true);
        final harness = _Harness(
          [
            permissions,
            _FlowStep(
              'initialization',
              navigation: OnboardingStepNavigation.sideEffectOnly,
              completion: OnboardingStepCompletion.always,
              grants: {OnboardingReadiness.appStartup},
            ),
          ],
          onEntered: entries.add,
          onComplete: () async => completions++,
        );

        await harness.initialize();

        expect(harness.controller.failedStepId, 'permissions');
        expect(harness.controller.hasRecoverableError, isTrue);
        expect(harness.controller.currentStepId, isNull);
        expect(
          harness.controller.statusOf('permissions'),
          OnboardingStepStatus.failed,
        );
        expect(entries, isEmpty, reason: 'no stage starts on a failed read');
        expect(completions, 0);

        permissions.throws = false;
        await harness.controller.retry();

        expect(harness.controller.currentStep.id, 'permissions');
        expect(entries, ['permissions']);
        expect(harness.controller.hasRecoverableError, isFalse);
        harness.dispose();
      },
    );

    test('overlapping retries share one recovery attempt', () async {
      var reads = 0;
      var entries = 0;
      final first = Completer<bool>();
      final second = Completer<bool>();
      final controller = OnboardingController(
        steps: [
          OnboardingStep(
            id: 'permissions',
            shouldShow: () {
              reads++;
              if (reads == 1) {
                throw StateError('simulated initial read failure');
              }
              return reads == 2 ? first.future : second.future;
            },
            builder: (_) => const SizedBox(),
          ),
        ],
        onStepEntered: (_) => entries++,
      );
      await controller.initialize();
      expect(controller.hasRecoverableError, isTrue);

      final retry1 = controller.retry();
      final retry2 = controller.retry();
      first.complete(true);
      await retry1;
      final visit = controller.currentVisit;
      second.complete(true);
      await retry2;

      expect(
        reads,
        2,
        reason: 'a concurrent retry must not start a second read',
      );
      expect(entries, 1);
      expect(controller.currentVisit, visit);
      expect(controller.currentStep.id, 'permissions');
      expect(controller.hasRecoverableError, isFalse);
      controller.dispose();
    });

    test('a retry that fails again can still be retried', () async {
      var reads = 0;
      var recovered = false;
      final controller = OnboardingController(
        steps: [
          OnboardingStep(
            id: 'permissions',
            shouldShow: () async {
              reads++;
              if (!recovered) {
                throw StateError('simulated initial read failure');
              }
              return true;
            },
            builder: (_) => const SizedBox(),
          ),
        ],
      );
      await controller.initialize();
      expect(controller.hasRecoverableError, isTrue);

      await controller.retry();
      expect(reads, 2);
      expect(controller.failedStepId, 'permissions');
      expect(controller.hasRecoverableError, isTrue);

      recovered = true;
      await controller.retry();

      expect(reads, 3);
      expect(controller.currentStep.id, 'permissions');
      expect(controller.hasRecoverableError, isFalse);
      controller.dispose();
    });
  });

  group('decision lease', () {
    test('navigation is refused while a step action is pending', () async {
      final harness = _Harness([
        _FlowStep('welcome'),
        _FlowStep('login'),
        _FlowStep('scan'),
      ]);
      await harness.initialize();
      await harness.advance();
      expect(harness.controller.currentStep.id, 'login');
      final visit = harness.controller.currentVisit;

      expect(harness.controller.beginStepAction(visit), isTrue);
      expect(harness.controller.isActionPending, isTrue);
      expect(harness.controller.canGoBack, isFalse);

      harness.controller.back();
      await harness.controller.whenIdle;
      expect(harness.controller.currentStep.id, 'login');

      harness.controller.endStepAction(visit);
      expect(harness.controller.canGoBack, isTrue);

      await harness.back();
      expect(harness.controller.currentStep.id, 'welcome');
      harness.dispose();
    });

    test('a stale visit cannot claim the lease', () async {
      final harness = _Harness([_FlowStep('welcome'), _FlowStep('login')]);
      await harness.initialize();
      final stale = harness.controller.currentVisit;
      await harness.advance();

      expect(harness.controller.beginStepAction(stale), isFalse);
      expect(harness.controller.isActionPending, isFalse);
      harness.dispose();
    });
  });
}

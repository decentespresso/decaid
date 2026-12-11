import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/onboarding_feature/onboarding_controller.dart';

OnboardingStep _step(
  String id, {
  Set<OnboardingReadiness> readiness = const {},
  Set<OnboardingReadiness> grants = const {},
  Set<String> prerequisites = const {},
  bool isRequired = true,
  OnboardingStepNavigation navigation = OnboardingStepNavigation.revisitSafe,
  OnboardingStepCompletion completion = OnboardingStepCompletion.once,
  bool show = true,
}) => OnboardingStep(
  id: id,
  shouldShow: () async => show,
  builder: (_) => const SizedBox(key: ValueKey('builder')),
  readiness: readiness,
  grants: grants,
  prerequisites: prerequisites,
  isRequired: isRequired,
  navigation: navigation,
  completion: completion,
);

Matcher _failsWith(OnboardingFlowError reason) => throwsA(
  isA<InvalidOnboardingFlowException>().having(
    (error) => error.reason,
    'reason',
    reason,
  ),
);

void main() {
  group('validateOnboardingFlow accepts', () {
    test('an empty flow', () {
      expect(() => validateOnboardingFlow(const []), returnsNormally);
    });

    test('a unique, ordered flow without declared dependencies', () {
      expect(
        () => validateOnboardingFlow([
          _step('welcome'),
          _step('login'),
          _step('scan'),
        ]),
        returnsNormally,
      );
    });

    test('capabilities granted by an earlier step', () {
      expect(
        () => validateOnboardingFlow([
          _step(
            'initialization',
            grants: {OnboardingReadiness.appStartup},
            navigation: OnboardingStepNavigation.sideEffectOnly,
            completion: OnboardingStepCompletion.always,
          ),
          _step('scan', readiness: {OnboardingReadiness.appStartup}),
        ]),
        returnsNormally,
      );
    });

    test('step prerequisites pointing backwards', () {
      expect(
        () => validateOnboardingFlow([
          _step('initialization'),
          _step('scan', prerequisites: {'initialization'}),
        ]),
        returnsNormally,
      );
    });
  });

  group('validateOnboardingFlow rejects', () {
    test('a blank step id', () {
      expect(
        () => validateOnboardingFlow([_step('  ')]),
        _failsWith(OnboardingFlowError.emptyId),
      );
    });

    test('duplicate step ids', () {
      expect(
        () => validateOnboardingFlow([_step('welcome'), _step('welcome')]),
        _failsWith(OnboardingFlowError.duplicateId),
      );
    });

    test('an unknown prerequisite', () {
      expect(
        () => validateOnboardingFlow([
          _step('scan', prerequisites: {'ghost'}),
        ]),
        _failsWith(OnboardingFlowError.unknownPrerequisite),
      );
    });

    test('a dependency cycle', () {
      expect(
        () => validateOnboardingFlow([
          _step('a', prerequisites: {'b'}),
          _step('b', prerequisites: {'a'}),
        ]),
        _failsWith(OnboardingFlowError.dependencyCycle),
      );
    });

    test('a prerequisite registered after the step that needs it', () {
      expect(
        () => validateOnboardingFlow([
          _step('scan', prerequisites: {'initialization'}),
          _step('initialization'),
        ]),
        _failsWith(OnboardingFlowError.prerequisiteOrder),
      );
    });

    test('a readiness requirement no earlier step grants', () {
      expect(
        () => validateOnboardingFlow([
          _step('scan', readiness: {OnboardingReadiness.appStartup}),
        ]),
        _failsWith(OnboardingFlowError.missingCapability),
      );
    });

    test('a readiness requirement granted only by a later step', () {
      expect(
        () => validateOnboardingFlow([
          _step('scan', readiness: {OnboardingReadiness.appStartup}),
          _step('initialization', grants: {OnboardingReadiness.appStartup}),
        ]),
        _failsWith(OnboardingFlowError.missingCapability),
      );
    });
  });

  test('the controller validates its flow before running any step', () async {
    var shouldShowCalls = 0;
    OnboardingStep counting(String id) => OnboardingStep(
      id: id,
      shouldShow: () async {
        shouldShowCalls++;
        return true;
      },
      builder: (_) => const SizedBox(),
    );

    expect(
      () => OnboardingController(
        steps: [counting('welcome'), counting('welcome')],
      ),
      _failsWith(OnboardingFlowError.duplicateId),
    );
    expect(
      shouldShowCalls,
      0,
      reason: 'no impossible screen is ever evaluated',
    );
  });
}

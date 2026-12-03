import 'package:reaprime/src/onboarding_feature/onboarding_progress.dart';

/// Deterministic stand-in for the persisted wizard progress record.
///
/// Shared by the onboarding and settings tests so replay/reset coverage can
/// assert the record without a platform preferences implementation.
class InMemoryOnboardingProgressStore implements OnboardingProgressStore {
  OnboardingProgressRecord? record;
  bool failWrites = false;
  bool failClears = false;
  int saves = 0;
  int failedSaves = 0;
  int loads = 0;
  int clears = 0;

  @override
  Future<OnboardingProgressRecord?> load() async {
    loads++;
    return record;
  }

  @override
  Future<void> save(OnboardingProgressRecord record) async {
    saves++;
    if (failWrites) {
      failedSaves++;
      throw StateError('simulated progress write failure');
    }
    this.record = record;
  }

  @override
  Future<void> clear() async {
    clears++;
    if (failClears) {
      throw StateError('simulated progress clear failure');
    }
    record = null;
  }
}

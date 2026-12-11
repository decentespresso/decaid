import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

const int onboardingProgressVersion = 1;

const String onboardingProgressPreferenceKey = 'onboardingProgress';

@immutable
class OnboardingProgressRecord {
  const OnboardingProgressRecord({
    this.version = onboardingProgressVersion,
    this.currentStepId,
    this.completedStepIds = const <String>[],
    this.skippedStepIds = const <String>[],
    this.viewedStepIds = const <String>[],
    this.flowCompleted = false,
  });

  final int version;
  final String? currentStepId;
  final List<String> completedStepIds;
  final List<String> skippedStepIds;
  final List<String> viewedStepIds;
  final bool flowCompleted;

  Map<String, Object?> toJson() => <String, Object?>{
    'version': version,
    'currentStepId': currentStepId,
    'completed': completedStepIds,
    'skipped': skippedStepIds,
    'viewed': viewedStepIds,
    'flowCompleted': flowCompleted,
  };

  static OnboardingProgressRecord? decode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return null;
    }
    if (decoded is! Map) return null;
    final json = Map<String, Object?>.from(decoded);
    final version = json['version'];
    if (version is! int || version != onboardingProgressVersion) return null;
    final currentStepId = json['currentStepId'];
    if (currentStepId != null && currentStepId is! String) return null;
    final flowCompleted = json['flowCompleted'];
    if (flowCompleted != null && flowCompleted is! bool) return null;
    final completed = _readIds(json['completed']);
    if (completed == null) return null;
    final skipped = _readIds(json['skipped']);
    if (skipped == null) return null;
    final viewed = _readIds(json['viewed']);
    if (viewed == null) return null;
    return OnboardingProgressRecord(
      currentStepId: currentStepId as String?,
      completedStepIds: completed,
      skippedStepIds: skipped,
      viewedStepIds: viewed,
      flowCompleted: flowCompleted as bool? ?? false,
    );
  }

  static List<String>? _readIds(Object? value) {
    if (value == null) return const <String>[];
    if (value is! List) return null;
    final ids = <String>[];
    for (final entry in value) {
      if (entry is! String) return null;
      if (entry.trim().isEmpty) continue;
      if (ids.contains(entry)) continue;
      ids.add(entry);
    }
    return ids;
  }

  OnboardingProgressRecord reconcile(Iterable<String> knownStepIds) {
    final known = knownStepIds.toSet();
    final current = currentStepId;
    return OnboardingProgressRecord(
      version: version,
      currentStepId: current != null && known.contains(current)
          ? current
          : null,
      completedStepIds: _retainKnown(completedStepIds, known),
      skippedStepIds: _retainKnown(skippedStepIds, known),
      viewedStepIds: _retainKnown(viewedStepIds, known),
      flowCompleted: flowCompleted,
    );
  }

  static List<String> _retainKnown(List<String> ids, Set<String> known) {
    final retained = <String>[];
    for (final id in ids) {
      if (!known.contains(id)) continue;
      if (retained.contains(id)) continue;
      retained.add(id);
    }
    return List<String>.unmodifiable(retained);
  }

  OnboardingProgressRecord copyWith({
    int? version,
    String? currentStepId,
    List<String>? completedStepIds,
    List<String>? skippedStepIds,
    List<String>? viewedStepIds,
    bool? flowCompleted,
  }) => OnboardingProgressRecord(
    version: version ?? this.version,
    currentStepId: currentStepId ?? this.currentStepId,
    completedStepIds: completedStepIds ?? this.completedStepIds,
    skippedStepIds: skippedStepIds ?? this.skippedStepIds,
    viewedStepIds: viewedStepIds ?? this.viewedStepIds,
    flowCompleted: flowCompleted ?? this.flowCompleted,
  );

  @override
  String toString() =>
      'OnboardingProgressRecord(version: $version, current: $currentStepId, '
      'completed: $completedStepIds, skipped: $skippedStepIds, '
      'flowCompleted: $flowCompleted)';
}

abstract class OnboardingProgressStore {
  Future<OnboardingProgressRecord?> load();

  Future<void> save(OnboardingProgressRecord record);

  Future<void> clear();
}

class SharedPreferencesOnboardingProgressStore
    implements OnboardingProgressStore {
  SharedPreferencesOnboardingProgressStore({
    SharedPreferencesAsync? preferences,
  }) : _preferences = preferences ?? SharedPreferencesAsync();

  final SharedPreferencesAsync _preferences;

  @override
  Future<OnboardingProgressRecord?> load() async =>
      OnboardingProgressRecord.decode(
        await _preferences.getString(onboardingProgressPreferenceKey),
      );

  @override
  Future<void> save(OnboardingProgressRecord record) async {
    await _preferences.setString(
      onboardingProgressPreferenceKey,
      jsonEncode(record.toJson()),
    );
  }

  @override
  Future<void> clear() async {
    await _preferences.remove(onboardingProgressPreferenceKey);
  }
}

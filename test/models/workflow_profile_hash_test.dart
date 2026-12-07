import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/controllers/workflow_controller.dart';
import 'package:reaprime/src/models/data/profile.dart';
import 'package:reaprime/src/models/data/profile_hash.dart';
import 'package:reaprime/src/models/data/workflow.dart';
import 'package:reaprime/src/models/data/workflow_context.dart';

final _profileHashPattern = RegExp(r'^profile:[0-9a-f]{20}$');

Profile _sampleProfile() => Profile(
  version: '2',
  title: 'Sample profile',
  notes: 'Sample notes',
  author: 'Sample author',
  beverageType: BeverageType.espresso,
  steps: [
    ProfileStepPressure(
      name: 'preinfusion',
      transition: TransitionType.fast,
      volume: 0,
      seconds: 10,
      temperature: 93,
      sensor: TemperatureSensor.coffee,
      pressure: 3,
    ),
    ProfileStepFlow(
      name: 'pour',
      transition: TransitionType.smooth,
      volume: 36,
      seconds: 25,
      weight: 36,
      temperature: 93,
      sensor: TemperatureSensor.coffee,
      flow: 2,
    ),
  ],
  targetVolume: 36,
  targetWeight: 36,
  targetVolumeCountStart: 0,
  tankTemperature: 94,
);

Workflow _workflow({
  String id = 'workflow-1',
  String name = 'Morning espresso',
  String description = 'Daily shot',
  Profile? profile,
}) => Workflow(
  id: id,
  name: name,
  description: description,
  profile: profile ?? Defaults.createDefaultProfile(),
  context: WorkflowContext(targetDoseWeight: 18.0, targetYield: 36.0),
  steamSettings: SteamSettings.defaults(),
  hotWaterData: HotWaterData.defaults(),
  rinseData: RinseData.defaults(),
);

Object? _profileHashOf(Profile profile) =>
    _workflow(profile: profile).toJson()['profileHash'];

List<ProfileStep> _stepsWith(Profile profile, int index, ProfileStep step) =>
    List<ProfileStep>.of(profile.steps)..[index] = step;

void main() {
  test('current workflow JSON carries the embedded profile content hash', () {
    final workflow = _workflow();

    final json = workflow.toJson();
    expect(
      json.containsKey('profileHash'),
      isTrue,
      reason: 'a workflow observation must carry the profile content hash',
    );
    expect(json['profileHash'], matches(_profileHashPattern));
    expect(
      json['profileHash'],
      ProfileHash.calculateProfileHash(workflow.profile),
      reason: 'the hash is the existing host profile identity, not a new one',
    );
  });

  test('the hash is the profile identity for a pinned sample profile', () {
    expect(_profileHashOf(_sampleProfile()), 'profile:125bdde0bec53930dd16');
  });

  test('workflow name, description and profile metadata keep the hash', () {
    final profile = _sampleProfile();
    final before = _profileHashOf(profile);

    expect(
      _workflow(
        profile: profile,
        name: 'Evening espresso',
      ).toJson()['profileHash'],
      before,
    );
    expect(
      _workflow(
        profile: profile,
        description: 'Something else',
      ).toJson()['profileHash'],
      before,
    );
    expect(_profileHashOf(profile.copyWith(title: 'Renamed')), before);
    expect(_profileHashOf(profile.copyWith(author: 'Someone else')), before);
    expect(_profileHashOf(profile.copyWith(notes: 'New notes')), before);
  });

  test('same recipe content under different titles shares one hash', () {
    final first = _sampleProfile();
    final second = _sampleProfile().copyWith(
      title: 'Same recipe, other title',
      author: 'Other author',
      notes: 'Other notes',
    );

    expect(
      _workflow(
        id: 'workflow-a',
        name: 'First',
        profile: first,
      ).toJson()['profileHash'],
      _workflow(
        id: 'workflow-b',
        name: 'Second',
        profile: second,
      ).toJson()['profileHash'],
    );
  });

  test('every hash-relevant recipe field changes the hash', () {
    final base = _sampleProfile();
    final baseHash = _profileHashOf(base);
    final pressureStep = base.steps.first as ProfileStepPressure;
    final flowStep = base.steps.last as ProfileStepFlow;

    final changes = <String, Profile>{
      'version': base.copyWith(version: '3'),
      'beverage type': base.copyWith(beverageType: BeverageType.pourover),
      'tank temperature': base.copyWith(tankTemperature: 95),
      'target weight': base.copyWith(targetWeight: 40),
      'target volume': base.copyWith(targetVolume: 40),
      'target volume count start': base.copyWith(targetVolumeCountStart: 1),
      'step name': base.copyWith(
        steps: _stepsWith(
          base,
          0,
          ProfileStepPressure(
            name: 'bloom',
            transition: pressureStep.transition,
            volume: pressureStep.volume,
            seconds: pressureStep.seconds,
            temperature: pressureStep.temperature,
            sensor: pressureStep.sensor,
            pressure: pressureStep.pressure,
          ),
        ),
      ),
      'step pressure': base.copyWith(
        steps: _stepsWith(
          base,
          0,
          ProfileStepPressure(
            name: pressureStep.name,
            transition: pressureStep.transition,
            volume: pressureStep.volume,
            seconds: pressureStep.seconds,
            temperature: pressureStep.temperature,
            sensor: pressureStep.sensor,
            pressure: 4,
          ),
        ),
      ),
      'step temperature': base.copyWith(
        steps: _stepsWith(base, 1, flowStep.copyWith(temperature: 88)),
      ),
      'step flow': base.copyWith(
        steps: _stepsWith(
          base,
          1,
          ProfileStepFlow(
            name: flowStep.name,
            transition: flowStep.transition,
            volume: flowStep.volume,
            seconds: flowStep.seconds,
            weight: flowStep.weight,
            temperature: flowStep.temperature,
            sensor: flowStep.sensor,
            flow: 3,
          ),
        ),
      ),
    };

    for (final entry in changes.entries) {
      expect(
        _profileHashOf(entry.value),
        isNot(baseHash),
        reason: 'a ${entry.key} change must change the profile content hash',
      );
    }
  });

  test('an unsaved workflow still carries a hash', () {
    final unsaved = _workflow(
      id: 'never-stored',
      name: 'Unsaved edit',
      profile: _sampleProfile().copyWith(title: 'Edited but not saved'),
    );

    expect(
      unsaved.toJson()['profileHash'],
      ProfileHash.calculateProfileHash(unsaved.profile),
      reason: 'the hash describes the embedded content, not a stored record',
    );
  });

  test('a supplied profileHash is ignored and recomputed', () {
    final json = _workflow(profile: _sampleProfile()).toJson();
    final spoofed = 'profile:0123456789abcdef0123';

    final fromJson = Workflow.fromJson({...json, 'profileHash': spoofed});
    expect(fromJson.toJson()['profileHash'], json['profileHash']);
    expect(fromJson.toJson()['profileHash'], isNot(spoofed));

    final fromRecorded = Workflow.fromRecordedJson({
      ...json,
      'profileHash': spoofed,
    });
    expect(fromRecorded.toJson()['profileHash'], json['profileHash']);
  });

  test('a persistence round trip is idempotent', () {
    final json = _workflow(profile: _sampleProfile()).toJson();
    final stored = jsonDecode(jsonEncode(json)) as Map<String, dynamic>;

    final restored = Workflow.fromRecordedJson(stored).toJson();
    expect(
      restored,
      equals(json),
      reason:
          'a stored workflow must read back as the same document, so '
          'persistence and history keep working without a rewrite',
    );
    expect(restored['profileHash'], json['profileHash']);
  });

  test('a malformed profile still follows existing validation', () {
    final json = _workflow(profile: _sampleProfile()).toJson();

    expect(
      () => Workflow.fromJson({
        ...json,
        'profile': {
          'title': '',
          'steps': <Map<String, dynamic>>[],
          'tank_temperature': 93,
          'target_volume_count_start': 0,
        },
      }),
      throwsArgumentError,
      reason: 'the derived hash must not relax profile validation',
    );

    final recorded = Workflow.fromRecordedJson({
      ...json,
      'profile': {
        'title': 'Unknown profile',
        'steps': <Map<String, dynamic>>[],
      },
    });
    expect(recorded.toJson()['profileHash'], matches(_profileHashPattern));
  });
}

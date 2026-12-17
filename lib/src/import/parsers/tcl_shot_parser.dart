import 'dart:convert';
import 'dart:math';

import 'package:reaprime/src/controllers/scale_controller.dart';
import 'package:reaprime/src/import/parsers/de1app_serial.dart';
import 'package:reaprime/src/import/parsers/enjoyment_scale.dart';
import 'package:reaprime/src/import/parsers/shot_v2_json_parser.dart';
import 'package:reaprime/src/import/parsers/state_change_frames.dart';
import 'package:reaprime/src/import/parsers/tcl_parser.dart';
import 'package:reaprime/src/models/data/profile.dart';
import 'package:reaprime/src/models/data/shot_annotations.dart';
import 'package:reaprime/src/models/data/shot_record.dart';
import 'package:reaprime/src/models/data/shot_snapshot.dart';
import 'package:reaprime/src/models/data/workflow.dart';
import 'package:reaprime/src/models/data/workflow_context.dart';
import 'package:reaprime/src/models/device/machine.dart';
import 'package:uuid/uuid.dart';

class TclShotParser {
  TclShotParser._();

  static final _sampleLine = RegExp(r'^(espresso|scale)_[a-z_0-9]+ \{');

  static ParsedShot parse(String content, {bool metadataOnly = false}) {
    final profileJson = _profileBlock(content);
    var tclSource = profileJson == null
        ? content
        : content.replaceRange(profileJson.start, profileJson.end, '');
    if (metadataOnly) tclSource = _withoutSamples(tclSource);

    final duplicateKeys = <String>{};
    final duplicateTopLevelKeys = <String>{};
    final map = TclParser.parse(
      tclSource,
      duplicateKeys: duplicateKeys,
      duplicateTopLevelKeys: duplicateTopLevelKeys,
    );

    final clock = int.parse(map['clock'] as String);
    final baseTimestamp = DateTime.fromMillisecondsSinceEpoch(
      clock * 1000,
      isUtc: true,
    );

    final settings = _block(map['settings']);
    final machine = _block(map['machine']);
    final serial =
        duplicateTopLevelKeys.contains('clock') ||
            duplicateKeys.any(const {'machine', 'settings', 'sn'}.contains)
        ? De1appSerial.ambiguous
        : De1appSerial.fromBlock(
            machine,
            firmware: true,
          ).merge(De1appSerial.fromBlock(settings));

    final beanBrand = _str(settings['bean_brand']);
    final beanType = _str(settings['bean_type']);
    final beanNotes = _str(settings['bean_notes']);
    final roastLevel = _str(settings['roast_level']);
    final roastDate = _str(settings['roast_date']);

    final grinderModel = _str(settings['grinder_model']);
    final grinderSetting = _str(settings['grinder_setting']);

    final profileTitle = _str(settings['profile_title']) ?? '';
    final profileTargetWeight = _parseOptDouble(
      settings['final_desired_shot_weight'],
    );
    final embeddedProfile = metadataOnly || profileJson == null
        ? null
        : _profileFrom(profileJson.text);
    final profile =
        embeddedProfile ??
        Profile(
          version: '2',
          title: profileTitle,
          notes: '',
          author: '',
          beverageType: BeverageType.espresso,
          steps: [],
          targetWeight: profileTargetWeight,
          targetVolumeCountStart: 0,
          tankTemperature: 0,
        );

    final doseWeight = _parseOptDouble(settings['grinder_dose_weight']);
    final actualYield = _parseOptDouble(settings['drink_weight']);
    final targetYield =
        _parseOptDouble(settings['target_drink_weight']) ??
        profileTargetWeight ??
        actualYield;
    final tds = _parseOptDouble(settings['drink_tds']);
    final ey = _parseOptDouble(settings['drink_ey']);
    final enjoyment = rescaleDe1appEnjoyment(
      _parseOptDouble(settings['espresso_enjoyment']),
    );
    final espressoNotes = _str(settings['espresso_notes']);

    final annotations = ShotAnnotations(
      actualDoseWeight: doseWeight,
      actualYield: actualYield,
      drinkTds: tds,
      drinkEy: ey,
      enjoyment: enjoyment,
      espressoNotes: espressoNotes,
    );

    final context = WorkflowContext(
      targetDoseWeight: doseWeight,
      targetYield: targetYield,
      grinderModel: grinderModel,
      grinderSetting: grinderSetting,
      coffeeName: beanType,
      coffeeRoaster: beanBrand,
      baristaName: _str(settings['my_name']),
      drinkerName: _str(settings['drinker_name']),
    );

    final workflow = Workflow(
      id: const Uuid().v4(),
      name: embeddedProfile?.title ?? profileTitle,
      machine: serial.machine,
      profile: profile,
      context: context,
      steamSettings: SteamSettings.defaults(),
      hotWaterData: HotWaterData.defaults(),
      rinseData: RinseData.defaults(),
    );

    final measurements = metadataOnly
        ? const <ShotSnapshot>[]
        : _parseSnapshots(map, baseTimestamp, profile);

    final shot = ShotRecord(
      id: 'de1app-$clock',
      timestamp: baseTimestamp,
      measurements: measurements,
      workflow: workflow,
      annotations: annotations,
    );

    return ParsedShot(
      serial: serial,
      shot: shot,
      beanBrand: beanBrand,
      beanType: beanType,
      beanNotes: beanNotes,
      roastDate: roastDate,
      roastLevel: roastLevel,
      grinderModel: grinderModel,
      grinderSetting: grinderSetting,
    );
  }

  static Map<String, dynamic> _block(Object? value) {
    if (value is Map<String, dynamic>) return value;
    if (value is String && value.startsWith('sn ')) {
      return TclParser.parse(value);
    }
    return const {};
  }

  static _ProfileBlock? _profileBlock(String content) {
    final opening = RegExp(r'^profile \{', multiLine: true).firstMatch(content);
    if (opening == null) return null;

    final jsonStart = opening.end - 1;
    final closing = _closingBrace(content, jsonStart);
    if (closing < 0) return null;

    return _ProfileBlock(
      text: content.substring(jsonStart, closing + 1),
      start: opening.start,
      end: closing + 1,
    );
  }

  static Profile? _profileFrom(String text) {
    try {
      final json = jsonDecode(text) as Map<String, dynamic>;
      final profile = Profile.fromRecordedJson(json);
      return profile.steps.isEmpty ? null : profile;
    } catch (_) {
      return null;
    }
  }

  static int _closingBrace(String content, int start) {
    var depth = 0;
    var inString = false;

    for (var i = start; i < content.length; i++) {
      final char = content[i];

      if (inString) {
        if (char == r'\') {
          i++;
        } else if (char == '"') {
          inString = false;
        }
        continue;
      }

      if (char == '"') {
        inString = true;
      } else if (char == '{') {
        depth++;
      } else if (char == '}') {
        depth--;
        if (depth == 0) return i;
      }
    }

    return -1;
  }

  static String _withoutSamples(String content) => content
      .split('\n')
      .where((line) => !_sampleLine.hasMatch(line))
      .join('\n');

  static List<ShotSnapshot> _parseSnapshots(
    Map<String, dynamic> map,
    DateTime baseTimestamp,
    Profile profile,
  ) {
    final elapsed = _parseDoubleList(map['espresso_elapsed']);
    final pressure = _parseDoubleList(map['espresso_pressure']);
    final flow = _parseDoubleList(map['espresso_flow']);
    final flowWeight = _parseDoubleList(map['espresso_flow_weight']);
    final weight = _parseDoubleList(map['espresso_weight']);
    final tempBasket = _parseDoubleList(map['espresso_temperature_basket']);
    final tempMix = _parseDoubleList(map['espresso_temperature_mix']);
    final tempGoal = _parseDoubleList(map['espresso_temperature_goal']);
    final pressureGoal = _parseDoubleList(map['espresso_pressure_goal']);
    final flowGoal = _parseDoubleList(map['espresso_flow_goal']);

    if (elapsed.isEmpty) return [];

    final count = [
      elapsed,
      pressure,
      flow,
      tempBasket,
      tempMix,
      tempGoal,
      pressureGoal,
      flowGoal,
    ].where((l) => l.isNotEmpty).map((l) => l.length).reduce(min);

    final boundaries = _stepBoundaries(profile);
    final recordedFrames = framesFromStateChange(
      _parseDoubleList(map['espresso_state_change']),
    );
    final useRecordedFrames = recordedFrames.length >= count;

    final snapshots = <ShotSnapshot>[];
    for (var i = 0; i < count; i++) {
      final ts = baseTimestamp.add(
        Duration(milliseconds: (elapsed[i] * 1000).round()),
      );

      final frame = useRecordedFrames
          ? recordedFrames[i]
          : _frameForElapsed(elapsed[i], boundaries);

      final machineSnap = MachineSnapshot(
        timestamp: ts,
        state: const MachineStateSnapshot(
          state: MachineState.espresso,
          substate: MachineSubstate.pouring,
        ),
        flow: _at(flow, i),
        pressure: _at(pressure, i),
        targetFlow: _at(flowGoal, i),
        targetPressure: _at(pressureGoal, i),
        mixTemperature: _at(tempMix, i),
        groupTemperature: _at(tempBasket, i),
        targetMixTemperature: _at(tempGoal, i),
        targetGroupTemperature: _at(tempGoal, i),
        profileFrame: frame,
        steamTemperature: 0,
      );

      final weightSnap = i < weight.length
          ? WeightSnapshot(
              timestamp: ts,
              weight: weight[i],
              weightFlow: _at(flowWeight, i),
            )
          : null;

      snapshots.add(ShotSnapshot(machine: machineSnap, scale: weightSnap));
    }

    return snapshots;
  }

  static double _at(List<double> list, int i) =>
      i < list.length ? list[i] : 0.0;

  static List<double> _stepBoundaries(Profile profile) {
    final boundaries = <double>[];
    var cumulative = 0.0;
    for (final step in profile.steps) {
      cumulative += step.seconds;
      boundaries.add(cumulative);
    }
    return boundaries;
  }

  static int _frameForElapsed(double elapsedSeconds, List<double> boundaries) {
    for (var i = 0; i < boundaries.length; i++) {
      if (elapsedSeconds < boundaries[i]) return i;
    }
    return boundaries.isEmpty ? 0 : boundaries.length - 1;
  }

  static List<double> _parseDoubleList(dynamic value) {
    if (value == null) return [];
    if (value is List) {
      return value.map((e) => double.parse(e.toString())).toList();
    }
    final d = double.tryParse(value.toString());
    return d != null ? [d] : [];
  }

  static String? _str(dynamic value) {
    if (value == null) return null;
    final s = value.toString().trim();
    return s.isEmpty ? null : s;
  }

  static double? _parseOptDouble(dynamic value) {
    if (value == null) return null;
    if (value is num) return value.toDouble();
    final s = value.toString().trim();
    return s.isEmpty ? null : double.tryParse(s);
  }
}

class _ProfileBlock {
  final String text;
  final int start;
  final int end;
  const _ProfileBlock({
    required this.text,
    required this.start,
    required this.end,
  });
}

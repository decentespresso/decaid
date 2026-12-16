import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaprime/src/import/parsers/shot_v2_json_parser.dart';
import 'package:reaprime/src/import/parsers/tcl_shot_parser.dart';
import 'package:reaprime/src/services/database/database.dart' show AppDatabase;
import 'package:reaprime/src/services/database/mappers/shot_mapper.dart';

void main() {
  const captured = {'provenanceStatus': 'captured', 'serialNumber': '6262'};
  const unavailable = {'provenanceStatus': 'unavailable'};
  final legacy = File('test/fixtures/de1app/history/20231108T091544.shot')
      .readAsStringSync();
  final v2 = File('test/fixtures/de1app/history_v2/20240315T143022.json')
      .readAsStringSync();

  ParsedShot tcl(String machine, {String? setting}) {
    final source = setting == null
        ? legacy
        : legacy.replaceFirst('settings {', 'settings {\n\tsn $setting');
    return TclShotParser.parse('$source\nmachine {\n\t$machine\n}\n');
  }

  ParsedShot jsonShot({Object? setting, Object? state}) {
    final json = jsonDecode(v2) as Map<String, dynamic>;
    json['clock'] = 1699432544;
    json['app']['data'] = {
      'settings': {'sn': ?setting},
      'machine_state': {'sn': ?state},
    };
    return ShotV2JsonParser.parse(json);
  }

  test(
    'legacy firmware copy is sufficient; saved settings cannot supply it',
    () {
      expect(tcl('sn 6262').shot.workflow.machine?.toJson(), captured);
      expect(
        tcl('sn {6262}', setting: '6262').shot.workflow.machine?.toJson(),
        captured,
      );
      expect(
        TclShotParser.parse('$legacy\nmachine {sn 6262}').shot.workflow.machine
            ?.toJson(),
        captured,
      );
      for (final value in [
        'serial_number 6262',
        'sn 0',
        'sn {}',
        'sn mock6262',
        'sn 6262.0',
        'sn -1',
        'sn +6262',
        'sn 0x1876',
        'sn 99999999999',
        'sn 7777\n\tsn 6262',
      ]) {
        expect(
          tcl(value, setting: '6262').shot.workflow.machine?.toJson(),
          unavailable,
          reason: value,
        );
      }
      expect(
        tcl('sn 6262', setting: '7777').shot.workflow.machine?.toJson(),
        unavailable,
      );
    },
  );

  test('the original simulator fixture has no recorded machine', () {
    final source = File('test/fixtures/de1app/canonical_simulated.shot')
        .readAsStringSync();
    expect(
      TclShotParser.parse(source).shot.workflow.machine?.toJson(),
      unavailable,
    );
  });

  test('v2 and converted settings are hints, not firmware captures', () {
    for (final parsed in [
      jsonShot(),
      jsonShot(setting: 6262),
      jsonShot(state: '6262'),
      jsonShot(setting: '6262', state: 6262),
    ]) {
      expect(parsed.shot.workflow.machine?.toJson(), unavailable);
      expect(
        parsed.fillGapsFrom(tcl('sn 6262')).shot.workflow.machine?.toJson(),
        captured,
      );
    }
  });

  test('ambiguous data cannot be repaired by a later duplicate', () {
    final valid = tcl('sn 6262');
    for (final other in [
      tcl('sn 7777'),
      tcl('sn 0'),
      jsonShot(setting: '7777'),
      jsonShot(setting: 6262, state: 7777),
      jsonShot(setting: 'mock'),
      jsonShot(state: false),
      jsonShot(setting: 6262.0),
      TclShotParser.parse('$legacy\nmachine {sn 7777}\nmachine {sn 6262}'),
    ]) {
      final merged = valid.fillGapsFrom(other);
      expect(merged.shot.workflow.machine?.toJson(), unavailable);
      expect(
        valid.fillGapsFrom(merged).shot.workflow.machine?.toJson(),
        unavailable,
      );
    }
  });

  test('both outcomes survive SQLite and recorded workflow decoding', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    for (final (shot, expected) in [
      (tcl('sn 6262').shot, captured),
      (ShotV2JsonParser.parse(jsonDecode(v2)).shot, unavailable),
    ]) {
      await db.shotDao.insertShot(ShotMapper.toCompanion(shot));
      final row = await db.shotDao.getShotById(shot.id);
      expect(ShotMapper.fromRow(row!).workflow.machine?.toJson(), expected);
    }
  });
}

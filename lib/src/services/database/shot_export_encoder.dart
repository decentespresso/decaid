import 'dart:convert';
import 'dart:isolate';

import 'package:logging/logging.dart';
import 'package:reaprime/src/models/data/shot_record.dart' as domain;
import 'package:reaprime/src/services/database/database.dart' as db;
import 'package:reaprime/src/services/database/mappers/shot_mapper.dart';
import 'package:reaprime/src/services/export/deflated_segment.dart';
import 'package:reaprime/src/services/webserver/data_export/encoded_shot.dart';

typedef _EncodedRows = ({
  List<EncodedShot> shots,
  List<({String id, String error})> skipped,
});

final _log = Logger('ShotExportEncoder');

Future<List<EncodedShot>> encodeShotRows(List<db.ShotRecord> rows) async {
  final result = await Isolate.run(() => _encodeRows(rows));
  for (final skipped in result.skipped) {
    _log.warning('Skipping unreadable shot ${skipped.id}', skipped.error);
  }
  return result.shots;
}

_EncodedRows _encodeRows(List<db.ShotRecord> rows) {
  final shots = <EncodedShot>[];
  final skipped = <({String id, String error})>[];
  for (final row in rows) {
    final domain.ShotRecord shot;
    try {
      shot = ShotMapper.fromRow(row);
    } catch (e) {
      skipped.add((id: row.id, error: e.toString()));
      continue;
    }
    shots.add(encodeShot(shot));
  }
  return (shots: shots, skipped: skipped);
}

EncodedShot encodeShot(domain.ShotRecord shot) => (
  id: shot.id,
  timestamp: shot.timestamp,
  json: DeflatedSegment.compress(utf8.encode(jsonEncode(shot.toJson()))),
);

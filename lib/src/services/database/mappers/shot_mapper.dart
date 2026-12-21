import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:logging/logging.dart';
import 'package:reaprime/src/models/data/shot_annotations.dart';
import 'package:reaprime/src/models/data/shot_record.dart' as domain;
import 'package:reaprime/src/models/data/shot_snapshot.dart';
import 'package:reaprime/src/models/data/workflow.dart' as domain_workflow;
import 'package:reaprime/src/services/database/database.dart' as db;

typedef _RawSummaryRow = ({
  String id,
  DateTime timestamp,
  DateTime? createdAt,
  DateTime? updatedAt,
  Map<String, dynamic> workflowJson,
  Map<String, dynamic>? annotationsJson,
  String? stopReason,
});

class ShotMapper {
  static final Logger _log = Logger('ShotMapper');

  static List<domain.ShotRecord> fromRows(Iterable<db.ShotRecord> rows) {
    final records = <domain.ShotRecord>[];
    for (final row in rows) {
      try {
        records.add(fromRow(row));
      } catch (e) {
        _log.warning('Skipping unreadable shot ${row.id}', e);
      }
    }
    return records;
  }

  static ({
    domain_workflow.Workflow workflow,
    ShotAnnotations? annotations,
    DateTime createdAt,
    DateTime updatedAt,
  })
  _recordMetadata({
    required DateTime timestamp,
    required DateTime? createdAt,
    required DateTime? updatedAt,
    required Map<String, dynamic> workflowJson,
    required Map<String, dynamic>? annotationsJson,
  }) => (
    workflow: domain_workflow.Workflow.fromRecordedJson(workflowJson),
    annotations: annotationsJson == null
        ? null
        : ShotAnnotations.fromJson(annotationsJson),
    createdAt: createdAt ?? timestamp,
    updatedAt: updatedAt ?? createdAt ?? timestamp,
  );

  static List<domain.ShotSummary> summariesFromRows(Iterable<QueryRow> rows) {
    final rawRows = [for (final row in rows) _rawSummaryRow(row)];
    final summaries = <domain.ShotSummary>[];
    for (final row in rawRows) {
      try {
        summaries.add(_summaryFromRawRow(row));
      } catch (e) {
        _log.warning('Skipping unreadable shot ${row.id}', e);
      }
    }
    return summaries;
  }

  static domain.ShotSummary summaryFromRow(QueryRow row) =>
      _summaryFromRawRow(_rawSummaryRow(row));

  static _RawSummaryRow _rawSummaryRow(QueryRow row) {
    final id = row.read<String>('id');
    final timestamp = row.read<DateTime>('timestamp');
    row.readNullable<double>('target_dose_weight');
    row.readNullable<double>('target_yield');
    row.readNullable<double>('enjoyment');
    return (
      id: id,
      timestamp: timestamp,
      createdAt: row.readNullable<DateTime>('created_at'),
      updatedAt: row.readNullable<DateTime>('updated_at'),
      workflowJson: db.$ShotRecordsTable.$converterworkflowJson.fromSql(
        row.read<String>('workflow_json'),
      ),
      annotationsJson: db.$ShotRecordsTable.$converterannotationsJson.fromSql(
        row.readNullable<String>('annotations_json'),
      ),
      stopReason: row.readNullable<String>('stop_reason'),
    );
  }

  static domain.ShotSummary _summaryFromRawRow(_RawSummaryRow row) {
    final metadata = _recordMetadata(
      timestamp: row.timestamp,
      createdAt: row.createdAt,
      updatedAt: row.updatedAt,
      workflowJson: row.workflowJson,
      annotationsJson: row.annotationsJson,
    );
    return domain.ShotSummary(
      id: row.id,
      timestamp: row.timestamp,
      createdAt: metadata.createdAt,
      updatedAt: metadata.updatedAt,
      workflow: metadata.workflow,
      annotations: metadata.annotations,
      stopReason: row.stopReason,
    );
  }

  static domain.ShotRecord fromRow(db.ShotRecord row) {
    final metadata = _recordMetadata(
      timestamp: row.timestamp,
      createdAt: row.createdAt,
      updatedAt: row.updatedAt,
      workflowJson: row.workflowJson,
      annotationsJson: row.annotationsJson,
    );

    final measurements = (jsonDecode(row.measurementsJson) as List)
        .map((e) => ShotSnapshot.fromJson(e as Map<String, dynamic>))
        .toList();

    return domain.ShotRecord(
      id: row.id,
      timestamp: row.timestamp,
      createdAt: metadata.createdAt,
      updatedAt: metadata.updatedAt,
      measurements: measurements,
      workflow: metadata.workflow,
      annotations: metadata.annotations,
      stopReason: row.stopReason,
    );
  }

  static db.ShotRecordsCompanion toCompanion(domain.ShotRecord record) {
    final ctx = record.workflow.context;
    return db.ShotRecordsCompanion(
      id: Value(record.id),
      timestamp: Value(record.timestamp),
      createdAt: Value(record.createdAt),
      updatedAt: Value(record.updatedAt),

      profileTitle: Value(record.workflow.profile.title),
      grinderId: Value(ctx?.grinderId),
      grinderModel: Value(ctx?.grinderModel),
      grinderSetting: Value(ctx?.grinderSetting),
      beanBatchId: Value(ctx?.beanBatchId),
      coffeeName: Value(ctx?.coffeeName),
      coffeeRoaster: Value(ctx?.coffeeRoaster),
      targetDoseWeight: Value(ctx?.targetDoseWeight),
      targetYield: Value(ctx?.targetYield),
      enjoyment: Value(record.annotations?.enjoyment),
      espressoNotes: Value(record.annotations?.espressoNotes),
      stopReason: Value(record.stopReason),

      workflowJson: Value(record.workflow.toJson()),
      annotationsJson: Value(record.annotations?.toJson()),
      measurementsJson: Value(
        jsonEncode(record.measurements.map((m) => m.toJson()).toList()),
      ),
    );
  }
}

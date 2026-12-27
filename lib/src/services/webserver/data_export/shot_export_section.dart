import 'dart:collection';

import 'package:collection/collection.dart';
import 'package:reaprime/src/controllers/persistence_controller.dart';
import 'package:reaprime/src/models/data/shot_record.dart';
import 'package:reaprime/src/services/database/database.dart' as db;
import 'package:reaprime/src/services/database/shot_export_encoder.dart';
import 'package:reaprime/src/services/export/deflated_segment.dart';
import 'package:reaprime/src/services/webserver/data_export/backup_data_sources.dart';
import 'package:reaprime/src/services/webserver/data_export/data_export_section.dart';
import 'package:reaprime/src/services/webserver/data_export/data_transfer_limits.dart';
import 'package:reaprime/src/util/incremental_json_parser.dart';

class ShotExportSection implements DataExportSection {
  static const encoderCount = 2;

  final PersistenceController _controller;
  final PageCursor<db.ShotRecord> _pageShots;
  final int pageSize;

  ShotExportSection({
    required this._controller,
    required this._pageShots,
    this.pageSize = DataTransferLimits.shotExportPageSize,
  });

  @override
  String get filename => 'shots.json';

  @override
  Future<void> exportJson(JsonSink output) async {
    final emitter = JsonArrayEmitter(output);
    final encoding = Queue<Future<List<DeflatedSegment>>>();

    Future<void> writeNextPage() async {
      for (final shot in await encoding.removeFirst()) {
        emitter.addDeflated(shot);
        await Future<void>.delayed(Duration.zero);
      }
    }

    DateTime? cursorTimestamp;
    String? cursorId;
    while (true) {
      final page = await _pageShots(
        pageSize,
        afterTimestamp: cursorTimestamp,
        afterId: cursorId,
      );
      if (page.isEmpty) break;
      cursorTimestamp = page.last.timestamp;
      cursorId = page.last.id;
      encoding.add(encodeShotRows(page)..ignore());
      if (page.length < pageSize) break;
      if (encoding.length == encoderCount) await writeNextPage();
    }
    while (encoding.isNotEmpty) {
      await writeNextPage();
    }
    emitter.end();
  }

  @override
  Future<SectionImportResult> importJson(
    SectionJsonInput input,
    ConflictStrategy strategy,
  ) async {
    if (await input.open() != JsonContainerKind.array) {
      return const SectionImportResult(
        errors: ['Expected JSON array of shot records'],
      );
    }

    int imported = 0;
    int skipped = 0;
    final errors = SectionImportErrors();

    await for (final event in input.valuesAtDepth(1)) {
      try {
        final record = ShotRecord.fromRecordedJson(
          event.value as Map<String, dynamic>,
        );
        final existing = await _controller.storageService.getShot(record.id);

        if (existing != null) {
          if (strategy == ConflictStrategy.overwrite) {
            final contentChanged = !existing.sameContent(
              record,
              includeMeasurements: true,
            );
            final replacement = record.copyWith(
              createdAt:
                  existing.createdAt ?? record.createdAt ?? existing.timestamp,
              updatedAt: contentChanged
                  ? DateTime.now().toUtc()
                  : existing.updatedAt ??
                        existing.createdAt ??
                        existing.timestamp,
            );
            await _controller.updateShot(
              replacement,
              patch: _changedMetadata(
                existing.contentSignature(),
                replacement.contentSignature(),
              ),
              notifyPlugins: contentChanged,
              notifyApplication: false,
            );
            imported++;
          } else {
            skipped++;
          }
        } else {
          await _controller.storeShot(record, notifyApplication: false);
          imported++;
        }
      } catch (e) {
        errors.add('Failed to import shot: $e');
      }
    }

    if (imported > 0) {
      _controller.notifyShotsChanged();
    }

    return SectionImportResult(
      imported: imported,
      skipped: skipped,
      errors: errors.toList(),
    );
  }

  Map<String, dynamic> _changedMetadata(
    Map<String, dynamic> before,
    Map<String, dynamic> after,
  ) {
    final patch = <String, dynamic>{};
    for (final key in {...before.keys, ...after.keys}) {
      final oldValue = before[key];
      final newValue = after[key];
      if (const DeepCollectionEquality().equals(oldValue, newValue)) continue;
      patch[key] =
          oldValue is Map<String, dynamic> &&
              (newValue is Map<String, dynamic> || newValue == null)
          ? _changedMetadata(oldValue, newValue ?? <String, dynamic>{})
          : newValue;
    }
    return patch;
  }
}

import 'package:drift/drift.dart';
import 'package:reaprime/src/services/database/database.dart';
import 'package:reaprime/src/services/database/tables/shot_tables.dart';

part 'shot_dao.g.dart';

@DriftAccessor(tables: [ShotRecords])
class ShotDao extends DatabaseAccessor<AppDatabase> with _$ShotDaoMixin {
  ShotDao(super.db);

  // Timestamps are stored as TEXT (build.yaml store_date_time_values_as_text):
  // UTC values end in Z and local ones carry their offset (+02:00), so the
  // same table can hold both. Sorting that text is not chronological
  // ("…10:00Z" sorts after "…11:30+02:00", which is earlier), so every
  // ordering goes through julianday(), the same instant Drift already uses for
  // timestamp comparisons, with id as the tie-break so equal instants come back
  // in a fixed order. julianday() cannot use idx_shot_records_timestamp and
  // SQLite carries whole rows through a sort, so the paged and latest queries
  // sort ids only and then fetch those rows: the large measurements_json is
  // never sorted.
  List<OrderingTerm> _chronological($ShotRecordsTable s, {required bool asc}) {
    final mode = asc ? OrderingMode.asc : OrderingMode.desc;
    return [
      OrderingTerm(expression: s.timestamp.julianday, mode: mode),
      OrderingTerm(expression: s.id, mode: mode),
    ];
  }

  /// [_chronological] in the per-row form `select(...).orderBy` takes.
  List<OrderClauseGenerator<$ShotRecordsTable>> _chronologicalRows({
    required bool asc,
  }) => [for (final term in _chronological(shotRecords, asc: asc)) (_) => term];

  static const _latestIdSql =
      'SELECT id FROM shot_records '
      'ORDER BY julianday(timestamp) DESC, id DESC LIMIT 1';

  /// The rows with these [ids], in the order given.
  Future<List<ShotRecord>> _rowsInOrder(List<String> ids) async {
    if (ids.isEmpty) return const [];
    final rows = await (select(
      shotRecords,
    )..where((s) => s.id.isIn(ids))).get();
    final byId = {for (final r in rows) r.id: r};
    return [
      for (final id in ids)
        if (byId[id] != null) byId[id]!,
    ];
  }

  Future<List<String>> getAllShotIds() async {
    final query = selectOnly(shotRecords)..addColumns([shotRecords.id]);
    final rows = await query.get();
    return rows.map((row) => row.read(shotRecords.id)!).toList();
  }

  Future<ShotRecord?> getShotById(String id) {
    return (select(
      shotRecords,
    )..where((s) => s.id.equals(id))).getSingleOrNull();
  }

  Future<List<ShotRecord>> getAllShots() {
    return (select(shotRecords)..orderBy(_chronologicalRows(asc: false))).get();
  }

  Future<List<ShotRecord>> getShotsForExport({
    int limit = 200,
    DateTime? cursorTimestamp,
    String? cursorId,
  }) async {
    final s = shotRecords;
    final query = selectOnly(s)
      ..addColumns([s.id])
      ..orderBy(_chronological(s, asc: false))
      ..limit(limit);
    if (cursorTimestamp != null) {
      // Drift compares DateTime columns through julianday(), matching the order.
      query.where(
        s.timestamp.isSmallerThanValue(cursorTimestamp) |
            (s.timestamp.equals(cursorTimestamp) &
                s.id.isSmallerThanValue(cursorId!)),
      );
    }
    final ids = (await query.get()).map((r) => r.read(s.id)!).toList();
    return _rowsInOrder(ids);
  }

  Expression<bool>? _shotFilter({
    String? grinderId,
    String? grinderModel,
    String? beanBatchId,
    List<String>? beanBatchIds,
    String? coffeeName,
    String? coffeeRoaster,
    String? profileTitle,
    String? search,
    double? minEnjoyment,
  }) {
    final pattern = search == null || search.isEmpty ? null : '%$search%';
    final predicates = <Expression<bool>>[
      if (grinderId != null) shotRecords.grinderId.equals(grinderId),
      if (grinderModel != null) shotRecords.grinderModel.equals(grinderModel),
      if (beanBatchId != null) shotRecords.beanBatchId.equals(beanBatchId),
      if (beanBatchIds != null) shotRecords.beanBatchId.isIn(beanBatchIds),
      if (coffeeName != null) shotRecords.coffeeName.equals(coffeeName),
      if (coffeeRoaster != null)
        shotRecords.coffeeRoaster.equals(coffeeRoaster),
      if (profileTitle != null) shotRecords.profileTitle.equals(profileTitle),
      if (pattern != null)
        shotRecords.coffeeName.like(pattern) |
            shotRecords.coffeeRoaster.like(pattern) |
            shotRecords.profileTitle.like(pattern) |
            shotRecords.grinderModel.like(pattern) |
            shotRecords.espressoNotes.like(pattern),
      if (minEnjoyment != null)
        shotRecords.enjoyment.isBiggerOrEqualValue(minEnjoyment),
    ];
    if (predicates.isEmpty) return null;
    return predicates.reduce((a, b) => a & b);
  }

  Future<List<ShotRecord>> getShotsPaginated({
    int limit = 20,
    int offset = 0,
    String? grinderId,
    String? grinderModel,
    String? beanBatchId,
    List<String>? beanBatchIds,
    String? coffeeName,
    String? coffeeRoaster,
    String? profileTitle,
    String? search,
    double? minEnjoyment,
    bool ascending = false,
  }) async {
    if (beanBatchIds != null && beanBatchIds.isEmpty) return [];

    final query = selectOnly(shotRecords)..addColumns([shotRecords.id]);
    final filter = _shotFilter(
      grinderId: grinderId,
      grinderModel: grinderModel,
      beanBatchId: beanBatchId,
      beanBatchIds: beanBatchIds,
      coffeeName: coffeeName,
      coffeeRoaster: coffeeRoaster,
      profileTitle: profileTitle,
      search: search,
      minEnjoyment: minEnjoyment,
    );
    if (filter != null) {
      query.where(filter);
    }

    query
      ..orderBy(_chronological(shotRecords, asc: ascending))
      ..limit(limit, offset: offset);

    final ids = (await query.get())
        .map((r) => r.read(shotRecords.id)!)
        .toList();
    return _rowsInOrder(ids);
  }

  Future<int> countShots({
    String? grinderId,
    String? grinderModel,
    String? beanBatchId,
    List<String>? beanBatchIds,
    String? coffeeName,
    String? coffeeRoaster,
    String? profileTitle,
    String? search,
    double? minEnjoyment,
  }) async {
    if (beanBatchIds != null && beanBatchIds.isEmpty) return 0;

    final countExpr = shotRecords.id.count();
    final query = selectOnly(shotRecords)..addColumns([countExpr]);
    final filter = _shotFilter(
      grinderId: grinderId,
      grinderModel: grinderModel,
      beanBatchId: beanBatchId,
      beanBatchIds: beanBatchIds,
      coffeeName: coffeeName,
      coffeeRoaster: coffeeRoaster,
      profileTitle: profileTitle,
      search: search,
      minEnjoyment: minEnjoyment,
    );
    if (filter != null) {
      query.where(filter);
    }

    final result = await query.getSingle();
    return result.read(countExpr) ?? 0;
  }

  Stream<List<ShotRecord>> watchAllShots() {
    return (select(
      shotRecords,
    )..orderBy(_chronologicalRows(asc: false))).watch();
  }

  Future<void> insertShot(ShotRecordsCompanion shot) {
    return into(shotRecords).insert(shot);
  }

  Future<void> upsertShot(ShotRecordsCompanion shot) {
    return into(shotRecords).insertOnConflictUpdate(shot);
  }

  Future<void> updateShot(ShotRecordsCompanion shot) {
    return (update(
      shotRecords,
    )..where((s) => s.id.equals(shot.id.value))).write(shot);
  }

  Future<void> deleteShot(String id) {
    return (delete(shotRecords)..where((s) => s.id.equals(id))).go();
  }

  Future<ShotRecord?> getLatestShot() async {
    final row = await customSelect(
      _latestIdSql,
      readsFrom: {shotRecords},
    ).getSingleOrNull();
    if (row == null) return null;
    return getShotById(row.read<String>('id'));
  }

  Future<ShotRecord?> getLatestShotMeta() async {
    final cols = shotRecords.$columns
        .where((c) => c.$name != 'measurements_json')
        .map((c) => c.$name)
        .join(', ');
    final result = await customSelect(
      "SELECT $cols, '[]' AS measurements_json "
      'FROM shot_records WHERE id = ($_latestIdSql)',
      readsFrom: {shotRecords},
    ).getSingleOrNull();
    if (result == null) return null;
    return shotRecords.map(result.data);
  }
}

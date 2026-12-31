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
  // SQLite carries whole rows through a sort, so the paged and export queries
  // sort ids only and then fetch those rows in the same transaction (_page),
  // and latest picks its id in a subquery: the large measurements_json is
  // never sorted. julianday() resolves to the millisecond, so two moments in
  // the same millisecond are ordered by id.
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

  Future<List<QueryRow>> _summaryRowsInOrder(List<String> ids) async {
    if (ids.isEmpty) return const [];
    final placeholders = List.filled(ids.length, '?').join(', ');
    final rows = await customSelect(
      'SELECT id, timestamp, target_dose_weight, target_yield, enjoyment, '
      'created_at, updated_at, workflow_json, annotations_json, stop_reason '
      'FROM shot_records WHERE id IN ($placeholders)',
      variables: [for (final id in ids) Variable<String>(id)],
      readsFrom: {shotRecords},
    ).get();
    final byId = {for (final row in rows) row.read<String>('id'): row};
    return [
      for (final id in ids)
        if (byId[id] != null) byId[id]!,
    ];
  }

  /// One page: choose its ids, then read those rows, inside one transaction.
  /// Drift runs no other statement until the transaction ends, so a delete
  /// cannot land between the two reads. Otherwise a page could come back short
  /// although later records exist, and export stops at a short page.
  Future<List<T>> _page<T>(
    Selectable<TypedResult> idQuery,
    Future<List<T>> Function(List<String> ids) rowsInOrder,
  ) => transaction(
    () async => rowsInOrder(
      (await idQuery.get()).map((r) => r.read(shotRecords.id)!).toList(),
    ),
  );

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
    return _page(query, _rowsInOrder);
  }

  static const _likeEscapeChar = r'\';

  static String _escapeLikeTerm(String term) {
    return term
        .replaceAll(r'\', r'\\')
        .replaceAll('%', r'\%')
        .replaceAll('_', r'\_');
  }

  static Expression<bool> _likeSearch(
    Expression<String> column,
    String pattern,
  ) => column.like(pattern, escapeChar: _likeEscapeChar);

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
    final pattern = search == null || search.isEmpty
        ? null
        : '%${_escapeLikeTerm(search)}%';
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
        _likeSearch(shotRecords.coffeeName, pattern) |
            _likeSearch(shotRecords.coffeeRoaster, pattern) |
            _likeSearch(shotRecords.profileTitle, pattern) |
            _likeSearch(shotRecords.grinderModel, pattern) |
            _likeSearch(shotRecords.espressoNotes, pattern),
      if (minEnjoyment != null)
        shotRecords.enjoyment.isBiggerOrEqualValue(minEnjoyment),
    ];
    if (predicates.isEmpty) return null;
    return predicates.reduce((a, b) => a & b);
  }

  Selectable<TypedResult> _paginatedShotIds({
    required int limit,
    required int offset,
    required bool ascending,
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
    return query;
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
    return _page(
      _paginatedShotIds(
        limit: limit,
        offset: offset,
        grinderId: grinderId,
        grinderModel: grinderModel,
        beanBatchId: beanBatchId,
        beanBatchIds: beanBatchIds,
        coffeeName: coffeeName,
        coffeeRoaster: coffeeRoaster,
        profileTitle: profileTitle,
        search: search,
        minEnjoyment: minEnjoyment,
        ascending: ascending,
      ),
      _rowsInOrder,
    );
  }

  Future<List<QueryRow>> getShotSummariesPaginated({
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
    return _page(
      _paginatedShotIds(
        limit: limit,
        offset: offset,
        grinderId: grinderId,
        grinderModel: grinderModel,
        beanBatchId: beanBatchId,
        beanBatchIds: beanBatchIds,
        coffeeName: coffeeName,
        coffeeRoaster: coffeeRoaster,
        profileTitle: profileTitle,
        search: search,
        minEnjoyment: minEnjoyment,
        ascending: ascending,
      ),
      _summaryRowsInOrder,
    );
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
    // One statement: the newest id and its row are read together.
    final row = await customSelect(
      'SELECT * FROM shot_records WHERE id = ($_latestIdSql)',
      readsFrom: {shotRecords},
    ).getSingleOrNull();
    return row == null ? null : shotRecords.map(row.data);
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

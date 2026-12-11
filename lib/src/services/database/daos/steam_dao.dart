import 'package:drift/drift.dart';
import 'package:reaprime/src/services/database/database.dart';
import 'package:reaprime/src/services/database/tables/steam_tables.dart';

part 'steam_dao.g.dart';

@DriftAccessor(tables: [SteamRecords])
class SteamDao extends DatabaseAccessor<AppDatabase> with _$SteamDaoMixin {
  SteamDao(super.db);

  // Chronological order over TEXT timestamps that may mix Z and +hh:mm forms:
  // see ShotDao._chronological. Export sorts ids only, then fetches them in
  // the same transaction (_page); latest picks its id in a subquery.
  List<OrderingTerm> _chronological($SteamRecordsTable s, {required bool asc}) {
    final mode = asc ? OrderingMode.asc : OrderingMode.desc;
    return [
      OrderingTerm(expression: s.timestamp.julianday, mode: mode),
      OrderingTerm(expression: s.id, mode: mode),
    ];
  }

  /// [_chronological] in the per-row form `select(...).orderBy` takes.
  List<OrderClauseGenerator<$SteamRecordsTable>> _chronologicalRows({
    required bool asc,
  }) => [
    for (final term in _chronological(steamRecords, asc: asc)) (_) => term,
  ];

  static const _latestIdSql =
      'SELECT id FROM steam_records '
      'ORDER BY julianday(timestamp) DESC, id DESC LIMIT 1';

  Future<List<SteamRecord>> _rowsInOrder(List<String> ids) async {
    if (ids.isEmpty) return const [];
    final rows = await (select(
      steamRecords,
    )..where((s) => s.id.isIn(ids))).get();
    final byId = {for (final r in rows) r.id: r};
    return [
      for (final id in ids)
        if (byId[id] != null) byId[id]!,
    ];
  }

  /// One page: choose its ids, then read those rows, inside one transaction.
  /// Drift runs no other statement until the transaction ends, so a delete
  /// cannot land between the two reads. Otherwise a page could come back short
  /// although later records exist, and export stops at a short page.
  Future<List<SteamRecord>> _page(Selectable<TypedResult> idQuery) =>
      transaction(
        () async => _rowsInOrder(
          (await idQuery.get()).map((r) => r.read(steamRecords.id)!).toList(),
        ),
      );

  Future<List<String>> getAllSteamIds() async {
    final query = selectOnly(steamRecords)..addColumns([steamRecords.id]);
    final rows = await query.get();
    return rows.map((row) => row.read(steamRecords.id)!).toList();
  }

  Future<SteamRecord?> getSteamById(String id) {
    return (select(
      steamRecords,
    )..where((s) => s.id.equals(id))).getSingleOrNull();
  }

  Future<List<SteamRecord>> getAllSteams() {
    return (select(
      steamRecords,
    )..orderBy(_chronologicalRows(asc: false))).get();
  }

  Future<List<SteamRecord>> getSteamsForExport({
    int limit = 200,
    DateTime? cursorTimestamp,
    String? cursorId,
  }) async {
    final s = steamRecords;
    final query = selectOnly(s)
      ..addColumns([s.id])
      ..orderBy(_chronological(s, asc: true))
      ..limit(limit);
    if (cursorTimestamp != null) {
      query.where(
        s.timestamp.isBiggerThanValue(cursorTimestamp) |
            (s.timestamp.equals(cursorTimestamp) &
                s.id.isBiggerThanValue(cursorId!)),
      );
    }
    return _page(query);
  }

  Future<SteamRecord?> getLatestSteam() async {
    // One statement: the newest id and its row are read together.
    final row = await customSelect(
      'SELECT * FROM steam_records WHERE id = ($_latestIdSql)',
      readsFrom: {steamRecords},
    ).getSingleOrNull();
    return row == null ? null : steamRecords.map(row.data);
  }

  Future<SteamRecord?> getLatestSteamMeta() async {
    final cols = steamRecords.$columns
        .where((c) => c.$name != 'measurements_json')
        .map((c) => c.$name)
        .join(', ');
    final result = await customSelect(
      "SELECT $cols, '[]' AS measurements_json "
      'FROM steam_records WHERE id = ($_latestIdSql)',
      readsFrom: {steamRecords},
    ).getSingleOrNull();
    if (result == null) return null;
    return steamRecords.map(result.data);
  }

  Future<void> insertSteam(SteamRecordsCompanion record) {
    return into(steamRecords).insert(record);
  }

  Future<void> upsertSteam(SteamRecordsCompanion record) {
    return into(steamRecords).insertOnConflictUpdate(record);
  }

  Future<void> updateSteam(SteamRecordsCompanion record) {
    return (update(
      steamRecords,
    )..where((s) => s.id.equals(record.id.value))).write(record);
  }

  Future<void> deleteSteam(String id) {
    return (delete(steamRecords)..where((s) => s.id.equals(id))).go();
  }
}

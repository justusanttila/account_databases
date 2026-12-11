/// Runs SQL on an open database, whatever library opened it: drift's
/// `customStatement` and `customSelect`, or `package:sqlite3` directly.
abstract interface class SqlRunner {
  Future<void> execute(String sql, [List<Object?> arguments = const []]);

  Future<List<Map<String, Object?>>> select(
    String sql, [
    List<Object?> arguments = const [],
  ]);
}

/// Copies the rows of the database attached as [alias] into the main one
/// (`ATTACH DATABASE ? AS alias` first, outside any transaction): the
/// plain merge of two databases whose rows have ids made on the device,
/// such as UUIDs, so the same id is the same row.
///
/// A row whose key the main database holds already is left as it is. A
/// table only in the attached database is skipped; for a table in both, the
/// columns they share are copied, so an older file still merges into a
/// newer schema. A table whose key is a lone integer (SQLite's row id, as
/// an auto-increment counter) gets new numbers, since the two counters
/// overlap; list it in [keepIntegerIds] when other rows refer to its
/// numbers. [skip] names tables not to copy at all, such as sync records.
/// Returns the tables copied.
Future<List<String>> copyAttachedRows(
  SqlRunner db, {
  required String alias,
  Set<String> skip = const {},
  Set<String> keepIntegerIds = const {},
}) async {
  final from = _quote(alias);
  final tables = await db.select(
    "SELECT name FROM $from.sqlite_master WHERE type = 'table' "
    "AND name NOT LIKE 'sqlite_%' ORDER BY name",
  );
  final mainTables = {
    for (final row in await db.select(
      "SELECT name FROM main.sqlite_master WHERE type = 'table'",
    ))
      row['name'] as String,
  };
  final copied = <String>[];
  for (final row in tables) {
    final table = row['name'] as String;
    if (skip.contains(table) || !mainTables.contains(table)) continue;
    final source = await _columns(db, alias, table);
    final target = await _columns(db, 'main', table);
    final keys = target.where((c) => c.pk > 0).toList();
    final renumber =
        keys.length == 1 &&
        keys.single.type.toUpperCase() == 'INTEGER' &&
        !keepIntegerIds.contains(table);
    final names = {for (final c in source) c.name};
    final columns = [
      for (final c in target)
        if (names.contains(c.name) && !(renumber && c.pk > 0)) _quote(c.name),
    ];
    if (columns.isEmpty) continue;
    final list = columns.join(', ');
    await db.execute(
      'INSERT OR IGNORE INTO main.${_quote(table)} ($list) '
      'SELECT $list FROM $from.${_quote(table)}',
    );
    copied.add(table);
  }
  return copied;
}

Future<List<({String name, String type, int pk})>> _columns(
  SqlRunner db,
  String schema,
  String table,
) async => [
  for (final row in await db.select(
    'PRAGMA ${_quote(schema)}.table_info(${_quote(table)})',
  ))
    (
      name: row['name'] as String,
      type: (row['type'] as String?) ?? '',
      pk: (row['pk'] as int?) ?? 0,
    ),
];

String _quote(String name) => '"${name.replaceAll('"', '""')}"';

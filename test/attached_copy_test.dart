import 'dart:io';

import 'package:account_databases/account_databases.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

class Runner implements SqlRunner {
  Runner(this.db);
  final Database db;

  @override
  Future<void> execute(
    String sql, [
    List<Object?> arguments = const [],
  ]) async => db.execute(sql, arguments);

  @override
  Future<List<Map<String, Object?>>> select(
    String sql, [
    List<Object?> arguments = const [],
  ]) async => [
    for (final row in db.select(sql, arguments)) {...row},
  ];
}

void main() {
  late Directory dir;

  setUp(() async => dir = await Directory.systemTemp.createTemp('copy'));
  tearDown(() => dir.delete(recursive: true));

  test('copies rows by id, renumbers counters, skips and adapts', () async {
    final otherPath = p.join(dir.path, 'other.db');
    final other = sqlite3.open(otherPath)
      ..execute('CREATE TABLE items (id TEXT PRIMARY KEY, title TEXT)')
      ..execute('CREATE TABLE history (id INTEGER PRIMARY KEY, item TEXT)')
      ..execute('CREATE TABLE sync_outbox (seq INTEGER PRIMARY KEY, x TEXT)')
      ..execute('CREATE TABLE only_there (a TEXT)')
      ..execute("INSERT INTO items VALUES ('a', 'theirs'), ('b', 'new')")
      ..execute("INSERT INTO history VALUES (1, 'b')")
      ..execute("INSERT INTO sync_outbox VALUES (1, 'x')");
    other.close();

    final main = sqlite3.open(p.join(dir.path, 'main.db'))
      ..execute(
        'CREATE TABLE items (id TEXT PRIMARY KEY, title TEXT, '
        "kind TEXT NOT NULL DEFAULT 'plain')",
      )
      ..execute('CREATE TABLE history (id INTEGER PRIMARY KEY, item TEXT)')
      ..execute('CREATE TABLE sync_outbox (seq INTEGER PRIMARY KEY, x TEXT)')
      ..execute("INSERT INTO items (id, title) VALUES ('a', 'mine')")
      ..execute("INSERT INTO history VALUES (1, 'a')")
      ..execute('ATTACH DATABASE ? AS other', [otherPath]);
    final copied = await copyAttachedRows(
      Runner(main),
      alias: 'other',
      skip: {'sync_outbox'},
    );
    main.execute('DETACH DATABASE other');

    expect(copied, ['history', 'items']);
    expect(
      main
          .select('SELECT id, title, kind FROM items ORDER BY id')
          .map((r) => [r['id'], r['title'], r['kind']]),
      [
        ['a', 'mine', 'plain'],
        ['b', 'new', 'plain'],
      ],
    );
    expect(
      main
          .select('SELECT id, item FROM history ORDER BY id')
          .map((r) => [r['id'], r['item']]),
      [
        [1, 'a'],
        [2, 'b'],
      ],
    );
    expect(main.select('SELECT * FROM sync_outbox'), isEmpty);
    main.close();
  });
}

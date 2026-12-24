import 'dart:convert';
import 'dart:io';

import 'package:account_databases/account_databases.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// An app whose database is a JSON list of items, with pictures beside it.
class FakeApp implements AccountDatabaseHooks {
  DatabaseSlot? openSlot;
  Directory? openFolder;
  final log = <String>[];
  final merges = <DatabaseMerge>[];

  static File dbIn(Directory folder) => File(p.join(folder.path, 'app.db'));

  List<String> get items => read(openFolder!);

  static List<String> read(Directory folder) {
    final file = dbIn(folder);
    if (!file.existsSync()) return [];
    return (jsonDecode(file.readAsStringSync()) as List).cast<String>();
  }

  void add(String item) {
    final file = dbIn(openFolder!);
    file.writeAsStringSync(jsonEncode([...items, item]));
  }

  @override
  Future<void> open(DatabaseSlot slot, Directory folder) async {
    expect(openSlot, isNull, reason: 'one database open at a time');
    openSlot = slot;
    openFolder = folder;
    final file = dbIn(folder);
    if (!file.existsSync()) file.writeAsStringSync('[]');
    log.add('open $slot');
  }

  @override
  Future<void> close() async {
    log.add('close $openSlot');
    openSlot = null;
    openFolder = null;
  }

  @override
  Future<bool> isEmpty(Directory folder) async => read(folder).isEmpty;

  @override
  Future<void> merge(DatabaseMerge merge) async {
    expect(merge.intoFolder.path, openFolder!.path);
    merges.add(merge);
    final incoming = read(merge.fromFolder);
    dbIn(
      openFolder!,
    ).writeAsStringSync(jsonEncode({...items, ...incoming}.toList()));
  }
}

void main() {
  late Directory root;
  late FakeApp app;
  const layout = DatabaseLayout(files: ['app.db'], folders: ['pictures']);

  Future<AccountDatabases> load() =>
      AccountDatabases.load(root: root, layout: layout, hooks: app);

  setUp(() async {
    root = await Directory.systemTemp.createTemp('account_databases');
    app = FakeApp();
  });

  tearDown(() => root.delete(recursive: true));

  test('signed out, the unsigned database opens', () async {
    final databases = await load();
    expect(databases.isFresh, isTrue);
    await databases.start(null);
    expect(databases.current, DatabaseSlot.unsigned);
    expect(app.openFolder!.path, p.join(root.path, 'unsigned'));
    expect(databases.question, isNull);
  });

  test('an empty unsigned database asks nothing at sign-in', () async {
    final databases = await load();
    await databases.start(null);
    await databases.signedIn('alice');
    expect(databases.current, DatabaseSlot.account('alice'));
    expect(databases.question, isNull);
    expect(app.log, ['open unsigned', 'close unsigned', 'open account alice']);
  });

  group('the first sign-in with unsigned data', () {
    late AccountDatabases databases;

    setUp(() async {
      databases = await load();
      await databases.start(null);
      app.add('draft');
      await databases.signedIn('alice');
    });

    test('asks, and shows only the account meanwhile', () async {
      expect(databases.question, const MergeUnsignedQuestion('alice'));
      expect(app.items, isEmpty);
    });

    test('merge moves the data into the account', () async {
      await databases.mergeUnsigned();
      expect(databases.question, isNull);
      expect(app.items, ['draft']);
      expect(app.merges.single.forgetsSync, isFalse);
      await databases.signedOut();
      expect(app.items, isEmpty, reason: 'the unsigned database is empty');
    });

    test('keep separate closes it to every sign-in', () async {
      await databases.keepUnsignedSeparate();
      expect(databases.question, isNull);
      expect(databases.unsignedOpenToMerge, isFalse);
      await databases.signedOut();
      expect(app.items, ['draft']);
      await databases.signedIn('bob');
      expect(databases.question, isNull);
      expect(app.items, isEmpty);
    });

    test('after allowing merging, the next sign-in is asked again', () async {
      await databases.keepUnsignedSeparate();
      await databases.signedOut();
      await databases.allowMerging();
      expect(databases.question, isNull, reason: 'nobody signed in to ask');
      await databases.signedIn('alice');
      expect(databases.question, const MergeUnsignedQuestion('alice'));
      await databases.mergeUnsigned();
      expect(app.items, ['draft']);
    });

    test('signing out unanswered leaves it open to merging', () async {
      await databases.signedOut();
      expect(databases.question, isNull);
      expect(databases.unsignedOpenToMerge, isTrue);
      await databases.signedIn('bob');
      expect(databases.question, const MergeUnsignedQuestion('bob'));
    });

    test('the decision survives a restart', () async {
      await databases.keepUnsignedSeparate();
      await app.close();
      final again = await load();
      expect(again.isFresh, isFalse);
      expect(again.unsignedOpenToMerge, isFalse);
      await again.start('alice');
      expect(again.question, isNull);
    });
  });

  test('a returning account keeps its own data apart', () async {
    final databases = await load();
    await databases.start('alice');
    app.add('alice story');
    await databases.signedIn('bob');
    expect(app.items, isEmpty);
    app.add('bob story');
    await databases.signedIn('alice');
    expect(app.items, ['alice story']);
    expect(databases.accounts, unorderedEquals(['alice', 'bob']));
  });

  test('pictures go with their database', () async {
    final databases = await load();
    await databases.start(null);
    app.add('draft');
    final pictures = Directory(p.join(app.openFolder!.path, 'pictures'))
      ..createSync();
    File(p.join(pictures.path, 'cover.png')).writeAsStringSync('png');
    await databases.signedIn('alice');
    await databases.mergeUnsigned();
    expect(
      File(p.join(app.openFolder!.path, 'pictures', 'cover.png')).existsSync(),
      isTrue,
    );
    expect(pictures.existsSync(), isFalse);
  });

  test('an account deleted here gives its data to the unsigned database, '
      'even when that is closed to merging', () async {
    final databases = await load();
    await databases.start(null);
    app.add('draft');
    await databases.signedIn('alice');
    await databases.keepUnsignedSeparate();
    app.add('alice story');
    await databases.accountDeletedHere('alice');
    expect(databases.current, DatabaseSlot.unsigned);
    expect(app.items, unorderedEquals(['draft', 'alice story']));
    expect(app.merges.single.forgetsSync, isTrue);
    expect(databases.accounts, isEmpty);
    expect(
      Directory(p.join(root.path, 'accounts', 'alice')).existsSync(),
      isFalse,
    );
  });

  test(
    'pictures kept from a cleared account move when it is deleted',
    () async {
      final databases = await load();
      await databases.start('alice');
      final pictures = Directory(p.join(app.openFolder!.path, 'pictures'))
        ..createSync();
      File(p.join(pictures.path, 'cover.png')).writeAsStringSync('png');
      await databases.clearAccount('alice', keep: ['pictures']);
      await databases.accountDeletedHere('alice');
      expect(databases.accounts, isEmpty);
      expect(
        File(
          p.join(app.openFolder!.path, 'pictures', 'cover.png'),
        ).existsSync(),
        isTrue,
      );
    },
  );

  test('after the sign-out a deletion brings, it still moves', () async {
    final databases = await load();
    await databases.start('alice');
    app.add('alice story');
    await databases.signedOut();
    await databases.accountDeletedHere('alice');
    expect(app.items, ['alice story']);
  });

  group('an account deleted elsewhere', () {
    late AccountDatabases databases;

    setUp(() async {
      databases = await load();
      await databases.start('alice', label: 'alice@example.com');
      app.add('alice story');
      await databases.signedOut();
    });

    test('asks before anything moves, and nothing offline', () async {
      await databases.checkDeletedAccounts((_) async => throw 'offline');
      expect(databases.question, isNull);
      await databases.checkDeletedAccounts((id) async => id == 'alice');
      expect(databases.question, const AccountDeletedQuestion('alice'));
      expect(app.items, isEmpty);
    });

    test('the question survives a restart, with the account\'s name', () async {
      await databases.checkDeletedAccounts((id) async => true);
      await app.close();
      final again = await load();
      await again.start(null);
      expect(again.question, const AccountDeletedQuestion('alice'));
      expect(again.labelOf('alice'), 'alice@example.com');
    });

    test('move to unsigned keeps its data', () async {
      await databases.checkDeletedAccounts((id) async => true);
      await databases.moveDeletedToUnsigned('alice');
      expect(databases.question, isNull);
      expect(app.items, ['alice story']);
    });

    test('delete from this device deletes it', () async {
      await databases.checkDeletedAccounts((id) async => true);
      await databases.deleteFromDevice('alice');
      expect(databases.question, isNull);
      expect(app.items, isEmpty);
      expect(databases.accounts, isEmpty);
    });

    test(
      'while another account is signed in, moving opens theirs again',
      () async {
        await databases.signedIn('bob');
        app.add('bob story');
        await databases.checkDeletedAccounts((id) async => id == 'alice');
        await databases.moveDeletedToUnsigned('alice');
        expect(databases.current, DatabaseSlot.account('bob'));
        expect(app.items, ['bob story']);
        await databases.signedOut();
        expect(app.items, ['alice story']);
      },
    );

    test('the signed-in account is never asked about', () async {
      await databases.signedIn('alice');
      final asked = <String>[];
      await databases.checkDeletedAccounts((id) async {
        asked.add(id);
        return true;
      });
      expect(asked, isEmpty);
    });
  });

  group('an account cleared from this device', () {
    late AccountDatabases databases;

    setUp(() async {
      databases = await load();
      await databases.start('alice', label: 'alice@example.com');
      app.add('alice story');
      final pictures = Directory(p.join(app.openFolder!.path, 'pictures'))
        ..createSync();
      File(p.join(pictures.path, 'cover.png')).writeAsStringSync('png');
      await databases.signedOut();
      app.add('unsigned story');
      await databases.keepUnsignedSeparate();
      await databases.signedIn('alice');
    });

    test('opens the unsigned data and starts the account empty', () async {
      await databases.clearAccount('alice');
      expect(databases.current, DatabaseSlot.unsigned);
      expect(app.items, ['unsigned story']);
      expect(databases.accounts, isEmpty);
      await databases.signedIn('alice');
      expect(app.items, isEmpty);
      expect(databases.question, isNull);
    });

    test('keeps the folders asked for, and the account with them', () async {
      await databases.clearAccount('alice', keep: ['pictures']);
      final folder = databases.folderOf(DatabaseSlot.account('alice'));
      expect(FakeApp.dbIn(folder).existsSync(), isFalse);
      expect(
        File(p.join(folder.path, 'pictures', 'cover.png')).existsSync(),
        isTrue,
      );
      expect(databases.labelOf('alice'), 'alice@example.com');
      await databases.signedIn('alice');
      expect(app.items, isEmpty);
    });

    test('leaves other accounts as they are', () async {
      await databases.signedIn('bob');
      app.add('bob story');
      await databases.clearAccount('alice');
      expect(databases.current, DatabaseSlot.account('bob'));
      expect(app.items, ['bob story']);
      await databases.signedIn('alice');
      expect(app.items, isEmpty);
    });
  });

  group('older data', () {
    late Directory legacy;

    setUp(() {
      legacy = Directory(p.join(root.path, 'legacy'))..createSync();
      File(p.join(legacy.path, 'app.db')).writeAsStringSync('["old"]');
      File(p.join(legacy.path, 'app.db-wal')).writeAsStringSync('wal');
      File(p.join(legacy.path, 'settings.json')).writeAsStringSync('{}');
    });

    test('moves into the unsigned database', () async {
      final databases = await load();
      await databases.adoptLegacy(legacy);
      await databases.start(null);
      expect(app.items, ['old']);
      expect(
        File(p.join(app.openFolder!.path, 'app.db-wal')).existsSync(),
        isTrue,
      );
      expect(File(p.join(legacy.path, 'app.db')).existsSync(), isFalse);
      expect(
        File(p.join(legacy.path, 'settings.json')).existsSync(),
        isTrue,
        reason: 'only the layout moves',
      );
    });

    test('moves into the account the device synced with', () async {
      final databases = await load();
      await databases.adoptLegacy(legacy, into: DatabaseSlot.account('alice'));
      await databases.start('alice');
      expect(app.items, ['old']);
      expect(databases.question, isNull);
      expect(databases.accounts, ['alice']);
    });

    test('a move cut short goes on at the next start', () async {
      const both = DatabaseLayout(
        files: ['app.db', 'edits.db'],
        folders: ['pictures'],
      );
      Future<AccountDatabases> load() =>
          AccountDatabases.load(root: root, layout: both, hooks: app);
      File(p.join(legacy.path, 'edits.db')).writeAsStringSync('edits');
      Directory(p.join(legacy.path, 'pictures')).createSync();
      File(
        p.join(legacy.path, 'pictures', 'cover.png'),
      ).writeAsStringSync('png');
      final folder = (await load()).folderOf(DatabaseSlot.unsigned);
      // The app ended once the first database was there.
      folder.createSync(recursive: true);
      File(p.join(legacy.path, 'app.db-wal')).deleteSync();
      File(
        p.join(legacy.path, 'app.db'),
      ).renameSync(p.join(folder.path, 'app.db'));

      final databases = await load();
      await databases.adoptLegacy(legacy);
      await databases.start(null);
      expect(app.items, ['old']);
      expect(File(p.join(folder.path, 'edits.db')).readAsStringSync(), 'edits');
      expect(
        File(p.join(folder.path, 'pictures', 'cover.png')).existsSync(),
        isTrue,
      );
    });

    test('nothing moves over a database the device already had', () async {
      final first = await load();
      await first.start(null);
      app.add('new');
      await app.close();
      final databases = await load();
      await databases.adoptLegacy(legacy);
      await databases.start(null);
      // The first start wrote no registry: nothing but the open database.
      expect(app.items, ['new']);
      expect(File(p.join(legacy.path, 'app.db')).existsSync(), isTrue);
    });

    test('can be split by copying', () async {
      final databases = await load();
      await databases.adoptLegacy(legacy);
      await databases.copyDatabase(
        DatabaseSlot.unsigned,
        DatabaseSlot.account('alice'),
      );
      expect(FakeApp.read(databases.folderOf(DatabaseSlot.account('alice'))), [
        'old',
      ]);
      expect(FakeApp.read(databases.folderOf(DatabaseSlot.unsigned)), ['old']);
    });

    test('only before start', () async {
      final databases = await load();
      await databases.start(null);
      expect(() => databases.adoptLegacy(legacy), throwsStateError);
    });
  });

  test('an export is a copy of the open database', () async {
    final databases = await load();
    await databases.start('alice');
    app.add('alice story');
    final out = Directory(p.join(root.path, 'export'));
    await databases.exportCurrent(out);
    expect(FakeApp.read(out), ['alice story']);
    expect(databases.current, DatabaseSlot.account('alice'));
    expect(app.openSlot, DatabaseSlot.account('alice'));
  });

  test('switches run in the order they came', () async {
    final databases = await load();
    await databases.start(null);
    final calls = [
      databases.signedIn('alice'),
      databases.signedOut(),
      databases.signedIn('bob'),
    ];
    await Future.wait(calls);
    expect(databases.current, DatabaseSlot.account('bob'));
  });

  test('an unsafe account id is refused', () {
    expect(() => DatabaseSlot.account('../x'), throwsArgumentError);
  });
}

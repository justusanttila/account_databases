import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'database_layout.dart';
import 'database_slot.dart';

/// What the app does with the databases on the device, as [AccountDatabases]
/// opens, closes and merges them.
abstract interface class AccountDatabaseHooks {
  /// Opens the database in [folder], which is now [slot]'s: the app's
  /// repositories, and anything built on them, read from it from now on.
  Future<void> open(DatabaseSlot slot, Directory folder);

  /// Lets go of every file of the open database, after stopping anything
  /// still writing to it (a sync round, an AI generation, a translation
  /// run) and saving what is typed. Its files may be moved or deleted once
  /// this returns.
  Future<void> close();

  /// Whether the database in [folder], which is closed, holds nothing the
  /// user made. Called only when the folder holds a database file.
  Future<bool> isEmpty(Directory folder);

  /// Copies the data of the closed database [DatabaseMerge.fromFolder]
  /// into the open one. The files outside the databases ([DatabaseLayout.
  /// folders]) are merged by [AccountDatabases] afterwards.
  Future<void> merge(DatabaseMerge merge);
}

/// One database's data going into another: the unsigned data into an
/// account on sign-in, or an account's data into the unsigned database when
/// the account is deleted.
class DatabaseMerge {
  const DatabaseMerge({
    required this.from,
    required this.fromFolder,
    required this.into,
    required this.intoFolder,
  });

  /// Whose data it is; its database is closed.
  final DatabaseSlot from;
  final Directory fromFolder;

  /// Where it goes: the database open now.
  final DatabaseSlot into;
  final Directory intoFolder;

  /// Whether what comes in leaves an account behind: its sync records, and
  /// any mark of which account it synced with, are not copied, so it stays
  /// on this device until another account takes it in.
  bool get forgetsSync => !from.isUnsigned && into.isUnsigned;
}

/// A decision [AccountDatabases] waits for from the user. Until it is
/// made, nothing of the data it concerns moves.
sealed class AccountDatabaseQuestion {
  const AccountDatabaseQuestion(this.accountId);

  final String accountId;
}

/// [accountId] signed in while the unsigned data is open to merging:
/// [AccountDatabases.mergeUnsigned] moves it into the account,
/// [AccountDatabases.keepUnsignedSeparate] keeps it apart, closed to every
/// sign-in until [AccountDatabases.allowMerging].
final class MergeUnsignedQuestion extends AccountDatabaseQuestion {
  const MergeUnsignedQuestion(super.accountId);

  @override
  bool operator ==(Object other) =>
      other is MergeUnsignedQuestion && other.accountId == accountId;

  @override
  int get hashCode => Object.hash(MergeUnsignedQuestion, accountId);
}

/// Account [accountId], whose data is on this device, was deleted (on
/// another device or in another app): [AccountDatabases.
/// moveDeletedToUnsigned] keeps its data as unsigned data,
/// [AccountDatabases.deleteFromDevice] deletes it.
final class AccountDeletedQuestion extends AccountDatabaseQuestion {
  const AccountDeletedQuestion(super.accountId);

  @override
  bool operator ==(Object other) =>
      other is AccountDeletedQuestion && other.accountId == accountId;

  @override
  int get hashCode => Object.hash(AccountDeletedQuestion, accountId);
}

/// Keeps one database for each account that signed in on this device and
/// one for what was made signed out, so each account sees only its own data
/// and signing out shows the unsigned data.
///
/// The databases live in folders under [root]: `unsigned/` and
/// `accounts/<id>/`, each holding the app's [layout]. A registry beside them
/// (`databases.json`) remembers the accounts and whether the unsigned data
/// is open to merging.
///
/// The unsigned data starts open to merging. A sign-in while it is open
/// and not empty asks [MergeUnsignedQuestion]; keeping it separate closes
/// it, and only [allowMerging] (a button where the app signs in) opens it
/// again, for the next sign-in to be asked. An account deleted in the app
/// gives its data back to the unsigned database ([accountDeletedHere]); one
/// found deleted elsewhere ([checkDeletedAccounts]) asks
/// [AccountDeletedQuestion] first, as the device's owner may not want
/// another person's data kept.
class AccountDatabases {
  AccountDatabases._(this.root, this.layout, this.hooks, this._registry);

  /// Reads the registry under [root], or starts one. Opens nothing: [start]
  /// does, once the app knows who is signed in.
  static Future<AccountDatabases> load({
    required Directory root,
    required DatabaseLayout layout,
    required AccountDatabaseHooks hooks,
  }) async {
    await root.create(recursive: true);
    final registry = await _Registry.read(_registryFile(root));
    return AccountDatabases._(root, layout, hooks, registry);
  }

  final Directory root;
  final DatabaseLayout layout;
  final AccountDatabaseHooks hooks;
  final _Registry _registry;

  final _changes = StreamController<void>.broadcast(sync: true);
  Future<void> _queue = Future.value();

  DatabaseSlot? _current;

  /// The account the merge question was last asked for, while it waits.
  String? _askMerge;

  /// The database open now; null before [start].
  DatabaseSlot? get current => _current;

  /// Fires after each change of [current], [question] or
  /// [unsignedOpenToMerge].
  Stream<void> get changes => _changes.stream;

  /// Whether the registry was made by this [load]: the first start of a
  /// build with per-account databases, when the app moves its older data in
  /// with [adoptLegacy] before [start].
  bool get isFresh => _registry.fresh;

  /// Whether the next sign-in may be asked to take the unsigned data.
  bool get unsignedOpenToMerge => _registry.openToMerge;

  /// The accounts with a database on this device.
  Iterable<String> get accounts => _registry.accounts.keys;

  /// What [accountId] was called when it last signed in here (its email),
  /// for a question about it once it can't sign in any more.
  String? labelOf(String accountId) => _registry.accounts[accountId]?.label;

  /// The decision waiting for the user, if any: a deleted account first,
  /// as its data stays shut until then.
  AccountDatabaseQuestion? get question {
    for (final MapEntry(:key, :value) in _registry.accounts.entries) {
      if (value.deleted) return AccountDeletedQuestion(key);
    }
    final ask = _askMerge;
    return ask == null ? null : MergeUnsignedQuestion(ask);
  }

  /// The folder of [slot]'s database.
  Directory folderOf(DatabaseSlot slot) => Directory(
    slot.isUnsigned
        ? p.join(root.path, 'unsigned')
        : p.join(root.path, 'accounts', slot.accountId!),
  );

  /// Moves the app's data from [from], where a build before per-account
  /// databases kept it, into [into]'s folder: unsigned, or the account the
  /// device synced with. Nothing moves when [into] has a database already,
  /// unless a move cut short put it there ([isFresh]): what it left behind
  /// follows. Call it before [start].
  Future<void> adoptLegacy(
    Directory from, {
    DatabaseSlot into = DatabaseSlot.unsigned,
  }) => _serial(() async {
    _requireStopped();
    final folder = folderOf(into);
    if (!await layout.isPresent(from)) return;
    if (!await layout.hasDatabase(folder)) {
      await layout.move(from, folder);
    } else if (isFresh) {
      await layout.moveRest(from, folder);
    } else {
      return;
    }
    if (!into.isUnsigned) _registry.accounts[into.accountId!] = _Account();
    await _save();
  });

  /// Copies [from]'s database to [to]'s, replacing what [to] held, for an
  /// app that splits its older data between accounts after [adoptLegacy].
  /// Call it before [start].
  Future<void> copyDatabase(DatabaseSlot from, DatabaseSlot to) =>
      _serial(() async {
        _requireStopped();
        await layout.copy(folderOf(from), folderOf(to));
        if (!to.isUnsigned) _registry.accounts[to.accountId!] = _Account();
        await _save();
      });

  /// Opens the first database: [signedIn]'s, or the unsigned one. [label]
  /// is what to call the account (see [labelOf]).
  Future<void> start(String? signedIn, {String? label}) => _serial(() async {
    if (_current != null) return;
    final slot = signedIn == null
        ? DatabaseSlot.unsigned
        : DatabaseSlot.account(signedIn);
    await _open(slot, label: label);
    if (signedIn != null) await _considerMerge(signedIn);
    _changed();
  });

  /// [accountId] signed in: its database opens, made empty when new.
  /// [label] is what to call the account (see [labelOf]).
  Future<void> signedIn(String accountId, {String? label}) => _serial(() async {
    final slot = DatabaseSlot.account(accountId);
    if (_current != slot) {
      _askMerge = null;
      await _switch(slot, label: label);
    } else if (label != null && labelOf(accountId) != label) {
      _registry.accounts[accountId]!.label = label;
      await _save();
    }
    await _considerMerge(accountId);
    _changed();
  });

  /// Nobody is signed in any more: the unsigned database opens. An
  /// unanswered merge question is dropped; the unsigned data stays as open
  /// to merging as it was.
  Future<void> signedOut() => _serial(() async {
    _askMerge = null;
    if (_current != DatabaseSlot.unsigned) await _switch(DatabaseSlot.unsigned);
    _changed();
  });

  /// Answers [MergeUnsignedQuestion]: the unsigned data goes into the
  /// signed-in account's database, and the unsigned database is left empty
  /// (and open to merging, though an empty one asks nothing).
  Future<void> mergeUnsigned() => _serial(() async {
    final accountId = _askMerge;
    final current = _current;
    if (accountId == null || current?.accountId != accountId) return;
    await _mergeInto(DatabaseSlot.unsigned, current!);
    _askMerge = null;
    _changed();
  });

  /// Answers [MergeUnsignedQuestion]: the unsigned data stays apart, and no
  /// sign-in is asked for it again until [allowMerging].
  Future<void> keepUnsignedSeparate() => _serial(() async {
    _askMerge = null;
    _registry.openToMerge = false;
    await _save();
    _changed();
  });

  /// Opens the unsigned data to merging again: the next sign-in is asked
  /// to take it, and the account signed in now, if any, is asked at once.
  Future<void> allowMerging() => _serial(() async {
    _registry.openToMerge = true;
    await _save();
    if (_current?.accountId case final accountId?) {
      await _considerMerge(accountId);
    }
    _changed();
  });

  /// Account [accountId] was deleted from this device: its data becomes
  /// unsigned data, without its sync records, whether or not the unsigned
  /// data is open to merging, and the unsigned database opens.
  Future<void> accountDeletedHere(String accountId) =>
      _serial(() => _moveToUnsigned(accountId));

  /// Asks [wasDeleted] about each account with data here that is not
  /// signed in, and asks [AccountDeletedQuestion] for each that was. An
  /// account that can't be asked about (offline) is asked about next time.
  Future<void> checkDeletedAccounts(
    Future<bool> Function(String accountId) wasDeleted,
  ) async {
    final ids = [
      for (final MapEntry(:key, :value) in _registry.accounts.entries)
        if (!value.deleted && key != _current?.accountId) key,
    ];
    for (final id in ids) {
      bool deleted;
      try {
        deleted = await wasDeleted(id);
      } on Object {
        continue;
      }
      if (!deleted) continue;
      await _serial(() async {
        final account = _registry.accounts[id];
        if (account == null || id == _current?.accountId) return;
        account.deleted = true;
        await _save();
        _changed();
      });
    }
  }

  /// Answers [AccountDeletedQuestion]: the deleted account's data becomes
  /// unsigned data, always allowed, and the unsigned database opens if
  /// nobody is signed in.
  Future<void> moveDeletedToUnsigned(String accountId) =>
      _serial(() => _moveToUnsigned(accountId));

  /// Answers [AccountDeletedQuestion]: the deleted account's data is
  /// deleted from this device.
  Future<void> deleteFromDevice(String accountId) => _serial(() async {
    final slot = DatabaseSlot.account(accountId);
    if (_current == slot) await _switch(DatabaseSlot.unsigned);
    await _deleteFolder(folderOf(slot));
    _registry.accounts.remove(accountId);
    await _save();
    _changed();
  });

  /// Deletes [accountId]'s database from this device, with its folders
  /// except those named in [keep] (automatic backups, say), and nowhere
  /// else: the account's next sign-in here starts from an empty database,
  /// which its sync fills again as on a new device. The unsigned database
  /// opens if the account's was open. With nothing kept, the account is
  /// forgotten here as by [deleteFromDevice].
  Future<void> clearAccount(
    String accountId, {
    Iterable<String> keep = const [],
  }) => _serial(() async {
    final slot = DatabaseSlot.account(accountId);
    if (_current == slot) await _switch(DatabaseSlot.unsigned);
    final folder = folderOf(slot);
    await layout.delete(folder, keep: keep);
    if (!await layout.isPresent(folder)) {
      await _deleteFolder(folder);
      _registry.accounts.remove(accountId);
      await _save();
    }
    _changed();
  });

  /// Copies the open database, with its files outside it, to [to]: an
  /// export of what the user sees now. The database closes for the copy and
  /// opens again.
  Future<void> exportCurrent(Directory to) => _serial(() async {
    final slot = _current;
    if (slot == null) throw StateError('Not started');
    await hooks.close();
    try {
      await layout.copy(folderOf(slot), to);
    } finally {
      await hooks.open(slot, folderOf(slot));
    }
  });

  Future<void> _moveToUnsigned(String accountId) async {
    final slot = DatabaseSlot.account(accountId);
    final signedOut = _current == null || _current == slot;
    if (_current == slot) await _switch(DatabaseSlot.unsigned);
    if (await layout.isPresent(folderOf(slot))) {
      if (_current == DatabaseSlot.unsigned) {
        await _mergeInto(slot, DatabaseSlot.unsigned);
      } else {
        // Someone else is signed in: the unsigned database opens for the
        // merge only, and their database opens again.
        final back = _current!;
        await _switch(DatabaseSlot.unsigned);
        try {
          await _mergeInto(slot, DatabaseSlot.unsigned);
        } finally {
          await _switch(back);
        }
      }
    }
    await _deleteFolder(folderOf(slot));
    _registry.accounts.remove(accountId);
    await _save();
    if (signedOut && _current == null) await _open(DatabaseSlot.unsigned);
    _changed();
  }

  /// Merges [from]'s closed database into [into]'s, which is open, then
  /// empties [from].
  Future<void> _mergeInto(DatabaseSlot from, DatabaseSlot into) async {
    final fromFolder = folderOf(from);
    final intoFolder = folderOf(into);
    if (await layout.hasDatabase(fromFolder)) {
      await hooks.merge(
        DatabaseMerge(
          from: from,
          fromFolder: fromFolder,
          into: into,
          intoFolder: intoFolder,
        ),
      );
    }
    await layout.mergeFolders(fromFolder, intoFolder);
    await layout.delete(fromFolder);
  }

  Future<void> _considerMerge(String accountId) async {
    _askMerge = null;
    if (!_registry.openToMerge) return;
    final unsigned = folderOf(DatabaseSlot.unsigned);
    if (!await layout.isPresent(unsigned)) return;
    if (await layout.hasDatabase(unsigned) && !await hooks.isEmpty(unsigned)) {
      _askMerge = accountId;
    } else if (!await layout.hasDatabase(unsigned)) {
      // Only files outside a database: they go with the account quietly.
      await layout.mergeFolders(unsigned, folderOf(_current!));
      await layout.delete(unsigned);
    }
  }

  Future<void> _switch(DatabaseSlot slot, {String? label}) async {
    if (_current != null) {
      await hooks.close();
      _current = null;
    }
    await _open(slot, label: label);
  }

  Future<void> _open(DatabaseSlot slot, {String? label}) async {
    final folder = folderOf(slot);
    await folder.create(recursive: true);
    if (slot.accountId case final id?) {
      final known = _registry.accounts[id];
      if (known == null ||
          known.deleted ||
          (label != null && known.label != label)) {
        // Signed in, so not deleted after all.
        _registry.accounts[id] = _Account(label: label ?? known?.label);
        await _save();
      }
    }
    // Current before the app hears of it, as what it rebuilds may ask.
    _current = slot;
    try {
      await hooks.open(slot, folder);
    } on Object {
      _current = null;
      rethrow;
    }
  }

  Future<void> _deleteFolder(Directory folder) async {
    await layout.delete(folder);
    try {
      if (await folder.exists() && await folder.list().isEmpty) {
        await folder.delete();
      }
    } on FileSystemException {
      // Left empty; harmless.
    }
  }

  void _requireStopped() {
    if (_current != null) {
      throw StateError('Only before start: a database is open');
    }
  }

  void _changed() {
    if (!_changes.isClosed) _changes.add(null);
  }

  Future<void> _save() => _registry.write(_registryFile(root));

  static File _registryFile(Directory root) =>
      File(p.join(root.path, 'databases.json'));

  /// Runs [work] after every earlier call has finished, so a sign-in and a
  /// sign-out arriving together switch in the order they came.
  Future<T> _serial<T>(Future<T> Function() work) {
    final result = _queue.then((_) => work());
    _queue = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  /// Stops telling listeners about changes. The open database stays as it
  /// is; the app closes it.
  Future<void> dispose() => _changes.close();
}

class _Account {
  _Account({this.deleted = false, this.label});

  String? label;

  /// Found deleted, waiting for [AccountDeletedQuestion]'s answer.
  bool deleted;
}

class _Registry {
  _Registry({required this.fresh, required this.openToMerge});

  /// Version 1: `{"version": 1, "unsignedOpenToMerge": bool,
  /// "accounts": {id: {"deleted": bool, "label": string?}}}`. A newer version is read for
  /// what this one knows.
  static const version = 1;

  final bool fresh;
  bool openToMerge;
  final accounts = <String, _Account>{};

  static Future<_Registry> read(File file) async {
    if (!await file.exists()) return _Registry(fresh: true, openToMerge: true);
    final json = jsonDecode(await file.readAsString()) as Map<String, Object?>;
    final registry = _Registry(
      fresh: false,
      openToMerge: json['unsignedOpenToMerge'] as bool? ?? true,
    );
    final accounts = json['accounts'] as Map<String, Object?>? ?? const {};
    for (final MapEntry(:key, :value) in accounts.entries) {
      final account = value as Map<String, Object?>? ?? const {};
      registry.accounts[key] = _Account(
        deleted: account['deleted'] as bool? ?? false,
        label: account['label'] as String?,
      );
    }
    return registry;
  }

  /// Written beside the old file and renamed over it, so a crash leaves
  /// one or the other whole.
  Future<void> write(File file) async {
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(
      const JsonEncoder.withIndent('  ').convert({
        'version': version,
        'unsignedOpenToMerge': openToMerge,
        'accounts': {
          for (final MapEntry(:key, :value) in accounts.entries)
            key: {'deleted': value.deleted, 'label': ?value.label},
        },
      }),
      flush: true,
    );
    await temp.rename(file.path);
  }
}

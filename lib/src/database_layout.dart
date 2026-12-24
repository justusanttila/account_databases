import 'dart:io';

import 'package:path/path.dart' as p;

/// What one database is on disk, inside its folder: its SQLite [files]
/// (with the journal files SQLite keeps beside them) and the [folders] of
/// files the app keeps outside them for the same data, such as pictures,
/// automatic backups or per-document notes. Everything else in a folder is
/// left alone.
class DatabaseLayout {
  const DatabaseLayout({required this.files, this.folders = const []});

  /// The SQLite files, by name, such as `slugger.db`.
  final List<String> files;

  /// The folders of files outside the database that belong to the same
  /// data, by name. Optional: an app that keeps nothing outside its
  /// database leaves it empty.
  final List<String> folders;

  /// SQLite keeps these beside a database while it is open or after a
  /// crash; they belong to it and go where it goes.
  static const companions = ['-wal', '-shm', '-journal'];

  /// Whether [folder] holds any of the database files.
  Future<bool> hasDatabase(Directory folder) async {
    for (final name in files) {
      if (await File(p.join(folder.path, name)).exists()) return true;
    }
    return false;
  }

  /// Whether [folder] holds anything of this layout: a database file or a
  /// folder with something in it.
  Future<bool> isPresent(Directory folder) async {
    if (await hasDatabase(folder)) return true;
    for (final name in folders) {
      final dir = Directory(p.join(folder.path, name));
      if (await dir.exists() && !await dir.list().isEmpty) return true;
    }
    return false;
  }

  /// Moves everything of this layout from [from] to [to]. The companions go
  /// before their database, so it never arrives without the journal it may
  /// still need, and the folders before both, so a move cut short leaves a
  /// database behind to show that it isn't done.
  Future<void> move(Directory from, Directory to) async {
    await to.create(recursive: true);
    await _moveFolders(from, to);
    for (final name in files) {
      for (final suffix in [...companions, '']) {
        final file = File(p.join(from.path, '$name$suffix'));
        if (await file.exists()) {
          await _moveFile(file, p.join(to.path, '$name$suffix'));
        }
      }
    }
  }

  /// Goes on with a [move] cut short: moves the databases [to] doesn't have
  /// yet, and the files of the folders it lacks.
  Future<void> moveRest(Directory from, Directory to) async => DatabaseLayout(
    files: [
      for (final name in files)
        if (!await File(p.join(to.path, name)).exists()) name,
    ],
    folders: folders,
  ).move(from, to);

  Future<void> _moveFolders(Directory from, Directory to) async {
    for (final name in folders) {
      final dir = Directory(p.join(from.path, name));
      if (!await dir.exists()) continue;
      final target = Directory(p.join(to.path, name));
      if (!await target.exists()) {
        try {
          await dir.rename(target.path);
          continue;
        } on FileSystemException {
          // Another volume, or a file in it is held open: copy instead.
        }
      }
      await _copyMissing(dir, target);
      await _deleteQuietly(dir);
    }
  }

  /// Copies everything of this layout from [from] to [to], replacing what
  /// [to] held. [from] must not be open.
  Future<void> copy(Directory from, Directory to) async {
    await to.create(recursive: true);
    await delete(to);
    for (final name in files) {
      for (final suffix in [...companions, '']) {
        final file = File(p.join(from.path, '$name$suffix'));
        if (await file.exists()) {
          await _copyFile(file, p.join(to.path, '$name$suffix'));
        }
      }
    }
    for (final name in folders) {
      final dir = Directory(p.join(from.path, name));
      if (await dir.exists()) {
        await _copyMissing(dir, Directory(p.join(to.path, name)));
      }
    }
  }

  /// Copies into [to]'s folders the files of [from]'s that [to] lacks: what
  /// a merge of the databases leaves to the files outside them. A file of
  /// the same name is taken to be the same file.
  Future<void> mergeFolders(Directory from, Directory to) async {
    for (final name in folders) {
      final dir = Directory(p.join(from.path, name));
      if (await dir.exists()) {
        await _copyMissing(dir, Directory(p.join(to.path, name)));
      }
    }
  }

  /// Deletes everything of this layout from [folder], except the folders
  /// named in [keep]; nothing else in it.
  Future<void> delete(
    Directory folder, {
    Iterable<String> keep = const [],
  }) async {
    for (final name in files) {
      for (final suffix in ['', ...companions]) {
        final file = File(p.join(folder.path, '$name$suffix'));
        if (await file.exists()) await file.delete();
      }
    }
    for (final name in folders) {
      if (keep.contains(name)) continue;
      final dir = Directory(p.join(folder.path, name));
      if (await dir.exists()) await dir.delete(recursive: true);
    }
  }

  static Future<void> _moveFile(File file, String path) async {
    try {
      await file.rename(path);
    } on FileSystemException {
      // rename can't cross volumes; a copy that completes is kept before
      // the original goes.
      await _copyFile(file, path);
      await file.delete();
    }
  }

  /// Copies [file] to [path] under another name first, so a copy cut short
  /// is never taken for the whole file.
  static Future<void> _copyFile(File file, String path) async {
    final part = await file.copy('$path.part');
    await part.rename(path);
  }

  static Future<void> _copyMissing(Directory from, Directory to) async {
    await to.create(recursive: true);
    await for (final entity in from.list(followLinks: false)) {
      final target = p.join(to.path, p.basename(entity.path));
      if (entity is File) {
        if (!await File(target).exists()) await _copyFile(entity, target);
      } else if (entity is Directory) {
        await _copyMissing(entity, Directory(target));
      }
    }
  }

  static Future<void> _deleteQuietly(Directory dir) async {
    try {
      await dir.delete(recursive: true);
    } on FileSystemException {
      // Copied already; what could not be removed is left behind.
    }
  }
}

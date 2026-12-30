# account_databases

One local database per account that signed in on the device, and one for
what was made signed out. Each sign-in sees only its own data; signing out
shows the unsigned data. Shared by the Anttila.dev apps (Slugger, ChapterAI,
Firelit, HonyakuAI). Plain Dart: the app opens, closes and merges its own
databases through `AccountDatabaseHooks`, and keeps the dialogs' wording
(scripts, stories, chats, books).

## How it behaves

- The databases live under one root: `unsigned/` and `accounts/<id>/`, each
  holding the app's `DatabaseLayout` (its SQLite files, with their `-wal`,
  `-shm` and `-journal` files, and opt-in folders of files kept outside the
  database). `databases.json` beside them is the registry.
- **The first sign-in** with unsigned data asks `MergeUnsignedQuestion`:
  *merge* moves the unsigned data into the account and leaves the unsigned
  database empty; *keep separate* closes the unsigned data to every sign-in.
  The app then shows an "Allow merging" button where it signs in
  (`allowMerging`); after it, the next sign-in, new or returning, is asked
  again. An empty unsigned database asks nothing.
- **Deleting the account in the app** gives its data to the unsigned
  database (`accountDeletedHere`), without its sync records.
- **An account deleted elsewhere** (`checkDeletedAccounts`, with
  encrypted_sync's `CloudDeletedAccounts.accountDeleted`) asks
  `AccountDeletedQuestion`: move its data to the unsigned database (always
  allowed, even while that is closed to merging) or delete it from the
  device. Its data stays shut until then; nothing is decided offline.
- **A merge** always goes from a closed database into the one open now
  (`AccountDatabaseHooks.merge`), as the apps' own restore and merge code
  already works on the live database. `copyAttachedRows` is the plain merge
  of two databases whose rows have UUIDs; the folders outside the database
  are merged by copying the files the target lacks.
- **Export** (`exportCurrent`) is a copy of the open database and its
  folders. An import goes into the open database, through the app's own
  restore.
- **Older data**: on the first start (`isFresh`) the app moves its existing
  files in with `adoptLegacy`, into the unsigned database or into the
  account the device synced with, and may split them with `copyDatabase`.

## What each app needs when it adopts it

- **`close()` must stop what writes to the database**: a sync round,
  ChapterAI's and Firelit's AI generation (which runs in the background),
  HonyakuAI's translation runs (bound to their book), and save what is
  typed. An app may ask before signing out while such work runs.
- **The account a device syncs with becomes the database's.** ChapterAI,
  Firelit and HonyakuAI bind the device to one account in
  `accountSync.accountId` (their "synced with another account" status); with
  a database per account, that binding is the database's account, and their
  older database goes to the bound account in `adoptLegacy`, not to the
  unsigned one.
- **Sync records stay with their account.** A merge with
  `DatabaseMerge.forgetsSync` must not copy drift_row_sync's `sync_*`
  tables, Slugger's `slugger_sync_*` tables and queued ops, or the rows'
  account tags. A merge into an account copies none either: the unsigned
  data never synced, and the next round sends it as new.
- **Folders outside the database**, per app:
  - Slugger: `seen/`, `ai-conversations/`.
  - ChapterAI and Firelit: the automatic backups (`backups/`,
    `chapterai_backups/`).
  - HonyakuAI: `book_images/`, `reader_images/`. Its full backup zip holds
    the support folder, the preferences and the secrets; it should hold the
    open database and its folders instead, and restore into the open
    database.
- **Merging into an account that has data**: ChapterAI and Firelit can use
  their `BackupMergeService`. The drift_row_sync apps want a "merge from
  another database" in drift_row_sync that treats the other database as a
  peer. Slugger copies rows with `copyAttachedRows`, its scripts having
  UUIDs.

## Checks

`dart analyze`, `dart format lib test`, `dart test`.

## License

MIT. See [LICENSE](LICENSE).

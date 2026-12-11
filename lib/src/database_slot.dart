/// One of the databases on the device: the one for data made while signed
/// out ([unsigned]), or one account's.
final class DatabaseSlot {
  const DatabaseSlot._(this.accountId);

  /// The database for what was made while nobody was signed in.
  static const unsigned = DatabaseSlot._(null);

  /// Account [accountId]'s database.
  factory DatabaseSlot.account(String accountId) {
    if (!_safeId.hasMatch(accountId)) {
      throw ArgumentError.value(accountId, 'accountId', 'not a safe name');
    }
    return DatabaseSlot._(accountId);
  }

  /// The account, or null for [unsigned].
  final String? accountId;

  bool get isUnsigned => accountId == null;

  /// An account id names a folder, so it keeps to characters every file
  /// system takes (account ids are UUIDs).
  static final _safeId = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

  @override
  bool operator ==(Object other) =>
      other is DatabaseSlot && other.accountId == accountId;

  @override
  int get hashCode => accountId.hashCode;

  @override
  String toString() => isUnsigned ? 'unsigned' : 'account $accountId';
}

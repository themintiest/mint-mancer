/// Why the Catalog couldn't be read, or a Package not be installed. The user
/// sees a message for each.
enum PackageFailure {
  /// The server couldn't be reached, or the connection broke.
  noConnection,

  /// The server doesn't have the file, or refused to send it.
  serverRefused,

  /// The file isn't the one the Catalog names: a wrong size or checksum.
  damaged,

  /// No signature by a key this App trusts, or a document that isn't what
  /// was signed for.
  untrusted,

  /// The Catalog is older than one this App accepted before.
  outdated,

  /// The Catalog has expired, or this computer's clock is wrong.
  expired,

  /// It needs a newer version of the App.
  needsNewerApp,

  /// It was made for an older version of the App.
  forOlderApp,

  /// The drive has too little free space.
  diskFull,

  /// A file couldn't be written or moved.
  cantWrite,
}

class PackageException implements Exception {
  const PackageException(this.failure, [this.detail = '']);

  final PackageFailure failure;

  /// Technical text for the log, never shown on screen.
  final String detail;

  @override
  String toString() => 'PackageException(${failure.name}: $detail)';
}

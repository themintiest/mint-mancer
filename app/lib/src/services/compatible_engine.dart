import 'package:mintmancer/src/services/package_manifests.dart';

/// The Engine versions a Package works with, as its manifest and the Catalog
/// give them: from [min], and up to but not including [below], if given.
class CompatibleEngine {
  const CompatibleEngine({required this.min, this.below});

  /// The `compatible_engine` in [json], or null when it isn't one.
  static CompatibleEngine? fromJson(Object? json) => switch (json) {
    {'min': final String min, 'below': final String below} => CompatibleEngine(
      min: min,
      below: below,
    ),
    {'min': final String min} => CompatibleEngine(min: min),
    _ => null,
  };

  final String min;
  final String? below;

  /// Whether the Engine [version] is too old for the Package.
  bool needsNewer(String version) => compareVersions(version, min) < 0;

  /// Whether the Engine [version] is too new for the Package.
  bool needsOlder(String version) => switch (below) {
    final String below => compareVersions(version, below) >= 0,
    null => false,
  };
}

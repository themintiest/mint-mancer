/// Asks whether the App may close, for example after asking the user about
/// a result that would be lost. Completes with false to keep it open.
typedef ExitCheck = Future<bool> Function();

/// The checks the App runs before its window closes. A Workspace adds its
/// own while it is shown, so the shell needn't know what a Workspace keeps.
class ExitGuard {
  final _checks = <ExitCheck>[];

  void add(ExitCheck check) => _checks.add(check);

  void remove(ExitCheck check) => _checks.remove(check);

  /// Runs the checks in turn, and completes with false as soon as one keeps
  /// the App open.
  Future<bool> mayExit() async {
    for (final check in List.of(_checks)) {
      if (!await check()) return false;
    }
    return true;
  }
}

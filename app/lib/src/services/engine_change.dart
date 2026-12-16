/// How a change made by [EngineSupervisor.withEngineStopped] went. Whether
/// the Engine came back afterwards is its status.
sealed class ChangeResult {
  const ChangeResult();
}

/// The change ran to its end.
class ChangeApplied extends ChangeResult {
  const ChangeApplied();
}

/// The change threw [error], or didn't run because the supervisor was
/// disposed.
class ChangeFailed extends ChangeResult {
  const ChangeFailed(this.error, [this.stackTrace]);

  final Object error;
  final StackTrace? stackTrace;
}

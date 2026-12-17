import 'dart:collection';

/// What happened to the Engine that the App records for diagnostics.
enum EngineEventKind {
  /// The Engine crashed during a GPU Job for the second time in a row, so
  /// Jobs run on the CPU for the rest of the session.
  switchedToCpu,

  /// The App ended the Engine because a cancelled Job didn't stop in time.
  endedForCancel,
}

/// One entry of [EngineEventRecord]. It names the Job and the Device by
/// their ids and the Device's name, never by a file path.
class EngineEvent {
  const EngineEvent({
    required this.at,
    required this.kind,
    this.jobId,
    this.deviceId,
    this.deviceName,
  });

  /// When it happened, in UTC.
  final DateTime at;

  final EngineEventKind kind;

  /// The Job running at that moment, or null when none was.
  final String? jobId;

  /// That Job's Device: its id (a GPU's Vulkan `deviceUUID`) and its name,
  /// as the Engine reported them; null when not known.
  final String? deviceId;
  final String? deviceName;
}

/// The App's record of Engine events in this session, kept in memory only.
/// It holds the last [capacity] events and counts those it dropped, so that
/// an Engine that keeps failing can't grow it without limit.
class EngineEventRecord {
  EngineEventRecord({this.capacity = defaultCapacity})
    : assert(capacity > 0, 'capacity must be positive');

  /// How many events a record keeps unless told otherwise.
  static const defaultCapacity = 50;

  /// The most events kept.
  final int capacity;

  final _events = ListQueue<EngineEvent>();

  /// The events kept, oldest first.
  List<EngineEvent> get events => List.unmodifiable(_events);

  /// How many earlier events were dropped to keep within [capacity].
  int get dropped => _dropped;
  var _dropped = 0;

  void add(EngineEvent event) {
    _events.addLast(event);
    if (_events.length > capacity) {
      _events.removeFirst();
      _dropped++;
    }
  }
}

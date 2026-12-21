import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/image/services/image_regions.dart';

export 'package:mintmancer/src/image/services/image_regions.dart'
    show ImageRegion;

/// The part of a result's full-size output that the Preview shows from 100%
/// zoom, in place of the Preview copy. Null until a part is read.
///
/// Only the part in view is read, so a very large output stays responsive.
/// The part read is rounded out to whole [_block]s, so that small moves of
/// the view don't need another read.
class FullResolutionCubit extends Cubit<ImageRegion?> {
  FullResolutionCubit(this._path, {required this.width, required this.height})
    : super(null);

  final String _path;

  /// The output's size in pixels.
  final int width;
  final int height;

  static const _block = 256;

  /// The part to read next, once the read under way finishes.
  ({int left, int top, int width, int height})? _wanted;
  ({int left, int top, int width, int height})? _reading;

  /// Failed reads so far. A read can fail for a moment, while another
  /// program (a virus scanner, say) holds the output, so it is tried again
  /// after 1 s, 2 s, 4 s and 8 s, whatever the view does meanwhile; after
  /// [_mostFailures] the output is taken as one that can't be read in parts,
  /// and the Preview copy stays.
  var _failures = 0;
  static const _mostFailures = 5;

  /// The wait before the next read, after a failed one.
  Timer? _retry;

  bool get _failed => _failures >= _mostFailures;

  /// Shows the rectangle of the output that is in view, in its pixels. Reads
  /// it unless the part already shown, or being read, holds it. The latest
  /// rectangle wins.
  void show(int left, int top, int width, int height) {
    if (_failed || isClosed) return;
    final l = (left.clamp(0, this.width) ~/ _block) * _block;
    final t = (top.clamp(0, this.height) ~/ _block) * _block;
    final r = math.min(this.width, _roundUp(left + width));
    final b = math.min(this.height, _roundUp(top + height));
    if (r <= l || b <= t) return;
    final wanted = (left: l, top: t, width: r - l, height: b - t);
    bool holds(({int left, int top, int width, int height})? part) =>
        part != null &&
        wanted.left >= part.left &&
        wanted.top >= part.top &&
        wanted.left + wanted.width <= part.left + part.width &&
        wanted.top + wanted.height <= part.top + part.height;
    final shown = state;
    if (shown != null &&
        shown.covers(wanted.left, wanted.top, wanted.width, wanted.height)) {
      _wanted = null;
      return;
    }
    if (holds(_reading)) {
      _wanted = null;
      return;
    }
    _wanted = wanted;
    if (_reading == null && _retry == null) unawaited(_readWanted());
  }

  static int _roundUp(int value) => (value + _block - 1) ~/ _block * _block;

  Future<void> _readWanted() async {
    while (!isClosed && !_failed) {
      final part = _wanted;
      if (part == null) break;
      _wanted = null;
      _reading = part;
      try {
        final region = await readImageRegion(
          _path,
          left: part.left,
          top: part.top,
          width: part.width,
          height: part.height,
        );
        if (!isClosed) emit(region);
      } on Object {
        // Held by another program, no codec for the format, or the file went
        // away: the Preview copy stays on screen meanwhile.
        _failures++;
        _wanted ??= part;
        if (!_failed) {
          _retry = Timer(Duration(seconds: 1 << (_failures - 1)), () {
            _retry = null;
            unawaited(_readWanted());
          });
        }
        break;
      }
    }
    _reading = null;
  }

  @override
  Future<void> close() {
    _retry?.cancel();
    return super.close();
  }
}

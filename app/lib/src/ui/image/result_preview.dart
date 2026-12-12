import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:mintmancer/src/l10n/generated/app_localizations.dart';
import 'package:mintmancer/src/state/image/full_resolution_cubit.dart';
import 'package:mintmancer/src/state/image/upscale_state.dart';
import 'package:mintmancer/src/theme/app_theme.dart';
import 'package:mintmancer/src/ui/image/preview_controls.dart';

/// The finished result beside the original: a split slider with "Before" on
/// the left and "After" on the right, which zoom and pan together.
///
/// The original is drawn at the output's size, so both sides line up. The
/// result is the Preview copy, until 100% zoom or closer, where the part of
/// the full-size output in view takes its place, when the copy shows less
/// than the output (see [UpscaleFinished.previewDiffers]).
///
/// Mouse: drag the split line to compare, drag elsewhere to pan, scroll to
/// zoom at the cursor, and double-click to switch between Fit and 1:1. The
/// Workspace's keys call [zoomIn], [zoomOut], [fit] and [actualSize].
class ResultPreview extends StatefulWidget {
  const ResultPreview({
    super.key,
    required this.originalPath,
    required this.finished,
  });

  final String originalPath;
  final UpscaleFinished finished;

  @override
  State<ResultPreview> createState() => ResultPreviewState();
}

class ResultPreviewState extends State<ResultPreview> {
  /// The most zoom, in screen pixels per output pixel: 800%.
  static const _maxZoom = 8.0;
  static const _zoomStep = 1.25;

  /// How far from the split line a drag still moves it, in logical pixels.
  static const _splitReach = 20.0;

  /// How far past the canvas's edge the image can be panned.
  static const _panMargin = 16.0;

  /// Whether the zoom follows the canvas's size: Fit.
  var _fitting = true;

  /// Logical pixels per output pixel, when not [_fitting]. On a scaled
  /// display, 1:1 (one screen pixel per output pixel) is less than 1.
  var _zoom = 1.0;

  /// How far the image's center is from the canvas's center.
  var _pan = Offset.zero;

  /// Where the split is, from 0 (all After) to 1 (all Before).
  var _split = 0.5;

  var _draggingSplit = false;
  int? _dragPointer;
  var _overSplit = false;
  Offset? _doubleTapAt;
  Size _view = Size.zero;

  FullResolutionCubit? _fullResolution;
  StreamSubscription<ImageRegion?>? _regions;
  ImageRegion? _region;
  ui.Image? _regionImage;

  double get _outputWidth => widget.finished.outputSize.width.toDouble();
  double get _outputHeight => widget.finished.outputSize.height.toDouble();

  double get _fitZoom => _view.isEmpty
      ? 1
      : math.min(_view.width / _outputWidth, _view.height / _outputHeight);

  double get _currentZoom {
    final fit = _fitZoom;
    return _fitting ? fit : _zoom.clamp(_leastZoom, math.max(fit, _mostZoom));
  }

  /// The least zoom: Fit, or 1:1 when Fit enlarges a small result.
  double get _leastZoom => math.min(_fitZoom, _actual);

  /// Screen pixels per logical pixel.
  double get _pixelRatio => MediaQuery.devicePixelRatioOf(context);

  /// The zoom, in logical pixels per output pixel, at which one output pixel
  /// fills one screen pixel: 1:1.
  double get _actual => 1 / _pixelRatio;

  double get _mostZoom => _maxZoom / _pixelRatio;

  /// Whether [zoom] shows one output pixel on a screen pixel or more, where
  /// the full-size output is worth showing.
  bool _atFullSize(double zoom) => zoom * _pixelRatio >= 0.999;

  Offset get _center => _view.center(Offset.zero);

  @override
  void initState() {
    super.initState();
    final finished = widget.finished;
    if (finished.previewDiffers) {
      final cubit = FullResolutionCubit(
        finished.output.outputPath,
        width: finished.outputSize.width,
        height: finished.outputSize.height,
      );
      _fullResolution = cubit;
      _regions = cubit.stream.listen(_decode);
    }
  }

  @override
  void dispose() {
    unawaited(_regions?.cancel());
    unawaited(_fullResolution?.close());
    _regionImage?.dispose();
    super.dispose();
  }

  void zoomIn() => _zoomAt(_currentZoom * _zoomStep, _center);

  void zoomOut() => _zoomAt(_currentZoom / _zoomStep, _center);

  void actualSize() => _zoomAt(_actual, _center);

  void fit() => setState(() {
    _fitting = true;
    _pan = Offset.zero;
  });

  /// Zooms to [target], keeping the point of the image under [focal] where
  /// it is.
  void _zoomAt(double target, Offset focal) {
    final fit = _fitZoom;
    final zoom = target.clamp(_leastZoom, math.max(fit, _mostZoom)).toDouble();
    final from = _imageRect(_currentZoom, _pan);
    final x = (focal.dx - from.left) / from.width;
    final y = (focal.dy - from.top) / from.height;
    final width = _outputWidth * zoom;
    final height = _outputHeight * zoom;
    final pan = Offset(
      focal.dx - x * width - (_view.width - width) / 2,
      focal.dy - y * height - (_view.height - height) / 2,
    );
    setState(() {
      _fitting = zoom == fit;
      _zoom = zoom;
      _pan = _fitting ? Offset.zero : _clampPan(pan, zoom);
    });
  }

  /// [pan], kept so that the image can't leave the canvas.
  Offset _clampPan(Offset pan, double zoom) {
    double clamp(double value, double image, double view) {
      final most = (image - view) / 2 + _panMargin;
      return most <= 0 ? 0 : value.clamp(-most, most);
    }

    return Offset(
      clamp(pan.dx, _outputWidth * zoom, _view.width),
      clamp(pan.dy, _outputHeight * zoom, _view.height),
    );
  }

  /// Where the whole image is on the canvas at [zoom] and [pan].
  Rect _imageRect(double zoom, Offset pan) {
    final width = _outputWidth * zoom;
    final height = _outputHeight * zoom;
    return Rect.fromLTWH(
      (_view.width - width) / 2 + pan.dx,
      (_view.height - height) / 2 + pan.dy,
      width,
      height,
    );
  }

  void _onDoubleTap() {
    if ((_currentZoom / _fitZoom - 1).abs() > 0.01) {
      fit();
    } else {
      _zoomAt(_actual, _doubleTapAt ?? _center);
    }
  }

  // Drags are read from the raw pointer events: the page's selectable area
  // around the Workspace would otherwise win them in the gesture arena.

  void _onPointerDown(PointerDownEvent event) {
    if (event.buttons != kPrimaryButton) return;
    _dragPointer = event.pointer;
    _draggingSplit =
        (event.localPosition.dx - _split * _view.width).abs() <= _splitReach;
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (event.pointer != _dragPointer) return;
    setState(() {
      if (_draggingSplit) {
        _split = (event.localPosition.dx / _view.width).clamp(0.0, 1.0);
      } else if (!_fitting) {
        // The zoom drawn, which a resize may have moved from the one chosen.
        _zoom = _currentZoom;
        _pan = _clampPan(_pan + event.localDelta, _zoom);
      }
    });
  }

  void _onPointerEnd(PointerEvent event) {
    if (event.pointer != _dragPointer) return;
    _dragPointer = null;
    if (_draggingSplit) setState(() => _draggingSplit = false);
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent) {
      _zoomAt(
        _currentZoom * math.exp(-event.scrollDelta.dy * 0.0015),
        event.localPosition,
      );
    }
  }

  void _onHover(PointerHoverEvent event) {
    final over =
        (event.localPosition.dx - _split * _view.width).abs() <= _splitReach;
    if (over != _overSplit) setState(() => _overSplit = over);
  }

  /// The rectangle of the output in view, in its pixels, with the image
  /// drawn at [image].
  ({int left, int top, int width, int height}) _inView(
    Rect image,
    double zoom,
  ) {
    final left = math.max(0, (-image.left / zoom).floor());
    final top = math.max(0, (-image.top / zoom).floor());
    final right = math.min(
      widget.finished.outputSize.width,
      ((_view.width - image.left) / zoom).ceil(),
    );
    final bottom = math.min(
      widget.finished.outputSize.height,
      ((_view.height - image.top) / zoom).ceil(),
    );
    return (left: left, top: top, width: right - left, height: bottom - top);
  }

  /// Asks for the part of the full-size output in view, at 100% or closer.
  void _showFullResolution(Rect image, double zoom) {
    final cubit = _fullResolution;
    if (cubit == null || !_atFullSize(zoom)) return;
    final view = _inView(image, zoom);
    cubit.show(view.left, view.top, view.width, view.height);
  }

  /// Whether all of the output in view is drawn at full resolution: from the
  /// Preview copy when it shows all the output does, or else from a part of
  /// the output read that covers the view.
  bool _fullResolutionInView(
    Rect image,
    double zoom,
    ImageRegion? region,
    ui.Image? regionImage,
  ) {
    if (!_atFullSize(zoom)) return false;
    if (!widget.finished.previewDiffers) return true;
    if (region == null || regionImage == null) return false;
    final view = _inView(image, zoom);
    return region.covers(view.left, view.top, view.width, view.height);
  }

  void _decode(ImageRegion? region) {
    if (region == null) return;
    ui.decodeImageFromPixels(
      region.pixels,
      region.width,
      region.height,
      ui.PixelFormat.rgba8888,
      (image) {
        // Decodes can finish out of order: only the part the cubit holds now
        // is shown, or a late, older part would hide the newer one, which
        // the cubit takes as on screen and doesn't read again.
        if (!mounted || !identical(region, _fullResolution?.state)) {
          image.dispose();
          return;
        }
        setState(() {
          _regionImage?.dispose();
          _regionImage = image;
          _region = region;
        });
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    // The preview's text belongs to its controls; a selectable area would
    // also take its drags.
    return SelectionContainer.disabled(
      child: LayoutBuilder(
        builder: (context, constraints) {
          _view = constraints.biggest;
          final zoom = _currentZoom;
          if (!_fitting) _pan = _clampPan(_pan, zoom);
          final image = _imageRect(zoom, _pan);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _showFullResolution(image, zoom);
          });
          final region = _region;
          final regionImage = _regionImage;
          final fullResolution = _fullResolutionInView(
            image,
            zoom,
            region,
            regionImage,
          );
          return Stack(
            key: const ValueKey('preview'),
            children: [
              Positioned.fill(
                child: Listener(
                  onPointerSignal: _onPointerSignal,
                  onPointerDown: _onPointerDown,
                  onPointerMove: _onPointerMove,
                  onPointerUp: _onPointerEnd,
                  onPointerCancel: _onPointerEnd,
                  child: MouseRegion(
                    cursor: _overSplit || _draggingSplit
                        ? SystemMouseCursors.resizeLeftRight
                        : SystemMouseCursors.grab,
                    onHover: _onHover,
                    child: GestureDetector(
                      // Takes the pointer everywhere, image or not.
                      behavior: HitTestBehavior.opaque,
                      onDoubleTapDown: (details) =>
                          _doubleTapAt = details.localPosition,
                      onDoubleTap: _onDoubleTap,
                      child: _layers(image, zoom, region, regionImage),
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 12,
                bottom: 12,
                child: PreviewZoomToolbar(
                  zoom: zoom * _pixelRatio,
                  onZoomIn: zoomIn,
                  onZoomOut: zoomOut,
                  onFit: fit,
                  onActualSize: actualSize,
                ),
              ),
              if (fullResolution)
                const Positioned(
                  right: 12,
                  bottom: 12,
                  child: FullResolutionChip(),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _layers(
    Rect image,
    double zoom,
    ImageRegion? region,
    ui.Image? regionImage,
  ) {
    final appColors = AppColors.of(context);
    final viewRect = Offset.zero & _view;
    final visible = image.intersect(viewRect);
    final split = _split * _view.width;
    final pixelated = zoom * _pixelRatio >= 2
        ? FilterQuality.none
        : FilterQuality.medium;
    Widget checker() => Positioned.fromRect(
      rect: visible.isEmpty ? Rect.zero : visible,
      child: const PreviewCheckerboard(),
    );
    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          checker(),
          Positioned.fromRect(
            rect: image,
            child: Image.file(
              File(widget.finished.output.previewPath),
              key: const ValueKey('preview-after'),
              fit: BoxFit.fill,
              filterQuality: pixelated,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            ),
          ),
          if (_atFullSize(zoom) && region != null && regionImage != null)
            Positioned.fromRect(
              rect: Rect.fromLTWH(
                image.left + region.left * zoom,
                image.top + region.top * zoom,
                region.width * zoom,
                region.height * zoom,
              ),
              child: RawImage(
                key: const ValueKey('full-resolution'),
                image: regionImage,
                fit: BoxFit.fill,
                filterQuality: pixelated,
              ),
            ),
          Positioned.fill(
            child: ClipRect(
              clipper: _LeftOf(split),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  checker(),
                  Positioned.fromRect(
                    rect: image,
                    child: Image.file(
                      File(widget.originalPath),
                      key: const ValueKey('preview-before'),
                      fit: BoxFit.fill,
                      filterQuality: FilterQuality.medium,
                      gaplessPlayback: true,
                      errorBuilder: (_, _, _) => const SizedBox.shrink(),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Positioned(
            left: 12,
            top: 12,
            child: PreviewSideLabel(AppLocalizations.of(context).previewBefore),
          ),
          Positioned(
            right: 12,
            top: 12,
            child: PreviewSideLabel(AppLocalizations.of(context).previewAfter),
          ),
          Positioned(
            left: split - 1,
            top: 0,
            bottom: 0,
            width: 2,
            child: ColoredBox(color: appColors.sliderDivider),
          ),
          Positioned(
            left: split - 18,
            top: _view.height / 2 - 18,
            child: DecoratedBox(
              key: const ValueKey('split-knob'),
              decoration: BoxDecoration(
                color: appColors.sliderKnob,
                shape: BoxShape.circle,
                boxShadow: kElevationToShadow[2],
              ),
              child: SizedBox.square(
                dimension: 36,
                child: Icon(
                  Icons.compare_arrows,
                  size: 20,
                  color: appColors.onSliderKnob,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Keeps what lies left of [x].
class _LeftOf extends CustomClipper<Rect> {
  const _LeftOf(this.x);

  final double x;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTWH(0, 0, x.clamp(0, size.width), size.height);

  @override
  bool shouldReclip(_LeftOf oldClipper) => oldClipper.x != x;
}

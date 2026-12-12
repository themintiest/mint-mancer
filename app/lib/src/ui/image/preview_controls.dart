import 'package:flutter/material.dart';
import 'package:mintmancer/src/l10n/generated/app_localizations.dart';
import 'package:mintmancer/src/theme/app_theme.dart';

// The parts drawn over the result's Preview: the checkerboard behind
// transparency, the side labels, the zoom toolbar and the full-resolution
// chip.

/// The transparency checkerboard.
class PreviewCheckerboard extends StatelessWidget {
  const PreviewCheckerboard({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return CustomPaint(
      painter: _CheckerPainter(colors.checkerLight, colors.checkerDark),
    );
  }
}

class _CheckerPainter extends CustomPainter {
  const _CheckerPainter(this.light, this.dark);

  final Color light;
  final Color dark;

  static const _square = 10.0;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = light);
    final paint = Paint()..color = dark;
    for (var y = 0; y * _square < size.height; y++) {
      for (var x = y.isEven ? 1 : 0; x * _square < size.width; x += 2) {
        canvas.drawRect(
          Rect.fromLTWH(x * _square, y * _square, _square, _square),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_CheckerPainter oldDelegate) =>
      oldDelegate.light != light || oldDelegate.dark != dark;
}

/// "Before" or "After", on the image.
class PreviewSideLabel extends StatelessWidget {
  const PreviewSideLabel(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.previewLabel,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
        child: Text(
          text,
          style: Theme.of(context).textTheme.labelMedium
              ?.copyWith(color: colors.onPreviewLabel),
        ),
      ),
    );
  }
}

class PreviewZoomToolbar extends StatelessWidget {
  const PreviewZoomToolbar({
    super.key,
    required this.zoom,
    required this.onZoomIn,
    required this.onZoomOut,
    required this.onFit,
    required this.onActualSize,
  });

  /// Screen pixels per output pixel.
  final double zoom;
  final VoidCallback onZoomIn;
  final VoidCallback onZoomOut;
  final VoidCallback onFit;
  final VoidCallback onActualSize;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    final percent = zoom * 100;
    return Material(
      color: colors.surface,
      elevation: 2,
      shape: const StadiumBorder(),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: l10n.zoomOut,
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.remove),
              onPressed: onZoomOut,
            ),
            SizedBox(
              width: 56,
              child: Text(
                l10n.zoomPercent(
                  percent < 10
                      ? percent.toStringAsFixed(1)
                      : '${percent.round()}',
                ),
                key: const ValueKey('zoom-percent'),
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
            IconButton(
              tooltip: l10n.zoomIn,
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.add),
              onPressed: onZoomIn,
            ),
            TextButton(onPressed: onFit, child: Text(l10n.zoomFit)),
            TextButton(
              onPressed: onActualSize,
              child: Text(l10n.zoomActualSize),
            ),
          ],
        ),
      ),
    );
  }
}

class FullResolutionChip extends StatelessWidget {
  const FullResolutionChip({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.secondaryContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
        child: Text(
          AppLocalizations.of(context).fullResolution,
          style: Theme.of(context).textTheme.labelMedium?.copyWith(
            color: colors.onSecondaryContainer,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

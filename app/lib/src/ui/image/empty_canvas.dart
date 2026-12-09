import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/l10n/generated/app_localizations.dart';
import 'package:mintmancer/src/state/incoming_files_cubit.dart';
import 'package:mintmancer/src/ui/shell/choose_image.dart';

/// The canvas before an image is chosen: a dashed drop target with the
/// "Choose an image…" button. It lights up while files are dragged over the
/// window.
class EmptyCanvas extends StatelessWidget {
  const EmptyCanvas({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final dragging = context.select(
      (IncomingFilesCubit cubit) => cubit.state.dragging,
    );
    return CustomPaint(
      foregroundPainter: _DashedBorderPainter(
        color: dragging ? colors.primary : colors.outline,
        width: dragging ? 2 : 1.5,
      ),
      child: AnimatedContainer(
        key: const ValueKey('drop-target'),
        duration: const Duration(milliseconds: 120),
        decoration: BoxDecoration(
          color: dragging ? colors.primaryContainer : colors.surface,
          borderRadius: BorderRadius.circular(_DashedBorderPainter.radius),
        ),
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              spacing: 12,
              children: [
                Icon(
                  Icons.upload_outlined,
                  size: 48,
                  color: dragging ? colors.primary : colors.onSurfaceVariant,
                ),
                Text(
                  l10n.dropTitle,
                  style: textTheme.titleLarge,
                  textAlign: TextAlign.center,
                ),
                Text(
                  l10n.dropOr,
                  style: TextStyle(color: colors.onSurfaceVariant),
                ),
                FilledButton(
                  onPressed: () => chooseImage(context),
                  child: Text(l10n.chooseImage),
                ),
                Text(
                  l10n.dropHint,
                  style: textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DashedBorderPainter extends CustomPainter {
  const _DashedBorderPainter({required this.color, required this.width});

  static const radius = 16.0;
  static const _dash = 8.0;
  static const _gap = 6.0;

  final Color color;
  final double width;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = width
      ..style = PaintingStyle.stroke;
    final inset = width / 2;
    final border = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(inset, inset, size.width - width, size.height - width),
          const Radius.circular(radius),
        ),
      );
    for (final metric in border.computeMetrics()) {
      for (var at = 0.0; at < metric.length; at += _dash + _gap) {
        canvas.drawPath(metric.extractPath(at, at + _dash), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorderPainter old) =>
      old.color != color || old.width != width;
}

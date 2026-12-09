import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// Shows a dialog whose readable text can be selected and copied, like the
/// rest of the App. Open every dialog through this.
///
/// A dialog is its own route, so the shell's selectable areas don't reach it.
Future<T?> showAppDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
}) => showDialog<T>(
  context: context,
  builder: (context) =>
      _HitOnlyOnContent(child: SelectionArea(child: builder(context))),
);

/// Passes pointer events to [child] only where its content is hit.
///
/// A selectable area takes every pointer event inside its bounds, and a
/// dialog's bounds are the whole window. Without this, a click outside the
/// dialog would go to the area instead of closing the dialog.
class _HitOnlyOnContent extends SingleChildRenderObjectWidget {
  const _HitOnlyOnContent({required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderHitOnlyOnContent();
}

class _RenderHitOnlyOnContent extends RenderProxyBox {
  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!super.hitTest(BoxHitTestResult(), position: position)) return false;
    return super.hitTest(result, position: position);
  }
}

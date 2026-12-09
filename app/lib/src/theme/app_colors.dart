import 'package:flutter/material.dart';

/// The App's color roles that Material's [ColorScheme] lacks.
///
/// Read them with `AppColors.of(context)`. The values for each color scheme
/// are in `design_tokens.dart`.
@immutable
class AppColors extends ThemeExtension<AppColors> {
  const AppColors({
    required this.windowBackground,
    required this.warning,
    required this.warningContainer,
    required this.onWarningContainer,
    required this.success,
    required this.sliderDivider,
    required this.sliderKnob,
    required this.onSliderKnob,
    required this.checkerLight,
    required this.checkerDark,
    required this.previewLabel,
    required this.onPreviewLabel,
  });

  /// The window behind panels, and the Settings and About pages.
  final Color windowBackground;

  /// Warning icons, and the Device dot when the CPU is used.
  final Color warning;

  /// Warning cards.
  final Color warningContainer;

  /// Text on [warningContainer].
  final Color onWarningContainer;

  /// The Device "Ready" dot and confirmations such as a finished Export.
  final Color success;

  /// The split line in the Preview.
  final Color sliderDivider;

  /// The Preview's split-slider knob.
  final Color sliderKnob;

  /// The icon on [sliderKnob].
  final Color onSliderKnob;

  /// The light squares of the transparency checkerboard.
  final Color checkerLight;

  /// The dark squares of the transparency checkerboard.
  final Color checkerDark;

  /// The background of the Preview's "Before" and "After" labels.
  final Color previewLabel;

  /// Text on [previewLabel].
  final Color onPreviewLabel;

  /// The [AppColors] of the closest [Theme].
  static AppColors of(BuildContext context) =>
      Theme.of(context).extension<AppColors>()!;

  @override
  AppColors copyWith({
    Color? windowBackground,
    Color? warning,
    Color? warningContainer,
    Color? onWarningContainer,
    Color? success,
    Color? sliderDivider,
    Color? sliderKnob,
    Color? onSliderKnob,
    Color? checkerLight,
    Color? checkerDark,
    Color? previewLabel,
    Color? onPreviewLabel,
  }) => AppColors(
    windowBackground: windowBackground ?? this.windowBackground,
    warning: warning ?? this.warning,
    warningContainer: warningContainer ?? this.warningContainer,
    onWarningContainer: onWarningContainer ?? this.onWarningContainer,
    success: success ?? this.success,
    sliderDivider: sliderDivider ?? this.sliderDivider,
    sliderKnob: sliderKnob ?? this.sliderKnob,
    onSliderKnob: onSliderKnob ?? this.onSliderKnob,
    checkerLight: checkerLight ?? this.checkerLight,
    checkerDark: checkerDark ?? this.checkerDark,
    previewLabel: previewLabel ?? this.previewLabel,
    onPreviewLabel: onPreviewLabel ?? this.onPreviewLabel,
  );

  @override
  AppColors lerp(AppColors? other, double t) {
    if (other == null) return this;
    Color mix(Color a, Color b) => Color.lerp(a, b, t)!;
    return AppColors(
      windowBackground: mix(windowBackground, other.windowBackground),
      warning: mix(warning, other.warning),
      warningContainer: mix(warningContainer, other.warningContainer),
      onWarningContainer: mix(onWarningContainer, other.onWarningContainer),
      success: mix(success, other.success),
      sliderDivider: mix(sliderDivider, other.sliderDivider),
      sliderKnob: mix(sliderKnob, other.sliderKnob),
      onSliderKnob: mix(onSliderKnob, other.onSliderKnob),
      checkerLight: mix(checkerLight, other.checkerLight),
      checkerDark: mix(checkerDark, other.checkerDark),
      previewLabel: mix(previewLabel, other.previewLabel),
      onPreviewLabel: mix(onPreviewLabel, other.onPreviewLabel),
    );
  }
}

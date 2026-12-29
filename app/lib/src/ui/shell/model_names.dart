import 'package:mintmancer/src/l10n/generated/app_localizations.dart';

/// How the Model [id] is named to the user: a Model this App doesn't know is
/// named by its id.
String modelName(AppLocalizations l10n, String id) => switch (id) {
  'RealESRGAN_x4plus' => l10n.modelNameQuality,
  'realesr-general-x4v3' => l10n.modelNameFast,
  _ => id,
};

/// What the Model [id] is for, or null when this App doesn't know it.
String? modelHint(AppLocalizations l10n, String id) => switch (id) {
  'RealESRGAN_x4plus' => l10n.modelHintQuality,
  'realesr-general-x4v3' => l10n.modelHintFast,
  _ => null,
};

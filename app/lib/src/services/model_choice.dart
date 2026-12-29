import 'package:mintmancer/src/services/protocol_types.dart';

/// The Model Jobs run with until the user chooses another.
const defaultModelId = 'RealESRGAN_x4plus';

/// The Model a Job runs with, and what the user should know about the choice.
class ModelChoice {
  const ModelChoice(this.model, {this.savedUnavailable = false});

  /// The Model, or null when none can run on the Device.
  final Model? model;

  /// Whether the user chose a Model that is missing, unusable or can't run on
  /// the Device, so that the App chose another one.
  final bool savedUnavailable;
}

/// Chooses, among those of [models] that can run on [device], the one whose id
/// the user [chosen], or null when they never chose one. When it can't be
/// used, that is [defaultModelId], or else the first usable one.
ModelChoice chooseModel(List<Model> models, String? chosen, {Device? device}) {
  final usable = models.where((model) => model.runsOn(device));
  Model? withId(String? id) => usable.where((m) => m.id == id).firstOrNull;
  return switch (withId(chosen)) {
    final Model model => ModelChoice(model),
    null => ModelChoice(
      withId(defaultModelId) ?? usable.firstOrNull,
      savedUnavailable: chosen != null,
    ),
  };
}

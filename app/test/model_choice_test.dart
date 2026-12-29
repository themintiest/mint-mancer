import 'package:flutter_test/flutter_test.dart';
import 'package:mintmancer/src/services/model_choice.dart';
import 'package:mintmancer/src/services/protocol_types.dart';

Model model(String id, {bool usable = true}) => Model(
  id: id,
  architecture: 'any',
  runtimes: const ['ncnn'],
  reason: usable ? null : const Unavailability('missing_files'),
);

final quality = model(defaultModelId);
final fast = model('fast');
final other = model('other');

void main() {
  for (final (situation, models, saved, chosen, savedUnavailable)
      in <(String, List<Model>, String?, String?, bool)>[
        ('never chosen', [fast, quality], null, defaultModelId, false),
        ('chosen', [quality, fast], 'fast', 'fast', false),
        (
          'the chosen one is gone',
          [other, quality],
          'fast',
          defaultModelId,
          true,
        ),
        (
          "the chosen one can't be used",
          [quality, model('fast', usable: false)],
          'fast',
          defaultModelId,
          true,
        ),
        (
          "the default can't be used",
          [model(defaultModelId, usable: false), other, fast],
          null,
          'other',
          false,
        ),
        ('no Model', [], null, null, false),
        ('none usable', [model('fast', usable: false)], 'fast', null, true),
      ]) {
    test('$situation: $chosen', () {
      final choice = chooseModel(models, saved);
      expect(choice.model?.id, chosen);
      expect(choice.savedUnavailable, savedUnavailable);
    });
  }
}

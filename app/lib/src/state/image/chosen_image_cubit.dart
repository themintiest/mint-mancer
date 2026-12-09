import 'package:flutter_bloc/flutter_bloc.dart';

/// What happened to files offered to the Image Workspace.
enum ImageOffer {
  /// The image was chosen.
  chosen,

  /// Another image is already chosen: ask the user before replacing it.
  needsReplaceConfirmation,

  /// More than one file: the whole offer is refused.
  tooManyFiles,

  /// No files: nothing to do.
  ignored,
}

/// The image the user chose for the next Job, by its path; null before one is
/// chosen.
class ChosenImageCubit extends Cubit<String?> {
  ChosenImageCubit() : super(null);

  /// Applies the rules for files arriving by drop or file picker: exactly one
  /// file is needed, and an image already chosen is replaced only after the
  /// user confirms ([replace]).
  ImageOffer offer(List<String> paths) {
    if (paths.isEmpty) return ImageOffer.ignored;
    if (paths.length > 1) return ImageOffer.tooManyFiles;
    if (state != null) return ImageOffer.needsReplaceConfirmation;
    emit(paths.single);
    return ImageOffer.chosen;
  }

  /// Replaces the chosen image with [path], once the user has confirmed.
  void replace(String path) => emit(path);
}

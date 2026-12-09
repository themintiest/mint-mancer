import 'package:file_selector/file_selector.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:mintmancer/src/l10n/generated/app_localizations.dart';
import 'package:mintmancer/src/state/incoming_files_cubit.dart';
import 'package:mintmancer/src/state/navigation_cubit.dart';
import 'package:mintmancer/src/state/settings_cubit.dart';

/// The image formats the App takes.
const imageExtensions = ['png', 'jpg', 'jpeg', 'webp'];

/// Hands files to the Image Workspace and shows it, from wherever they came:
/// a drop anywhere in the window, or a file picker.
void deliverFiles(BuildContext context, List<String> paths) {
  context.read<NavigationCubit>().showWorkspace(WorkspaceId.image);
  context.read<IncomingFilesCubit>().receive(paths);
}

/// Opens the Windows Open dialog for one image, and delivers the image the
/// user picks. Cancelling the dialog changes nothing.
Future<void> chooseImage(BuildContext context) async {
  final file = await openFile(
    acceptedTypeGroups: [
      XTypeGroup(
        label: AppLocalizations.of(context).imageFileType,
        extensions: imageExtensions,
      ),
    ],
  );
  if (file == null || !context.mounted) return;
  deliverFiles(context, [file.path]);
}

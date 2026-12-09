import 'package:flutter_bloc/flutter_bloc.dart';

/// Files the user handed to the App, by drag and drop or a file picker.
///
/// Each arrival is a new object, so the same files arriving twice are two
/// arrivals.
final class FileArrival {
  FileArrival(List<String> paths) : paths = List.unmodifiable(paths);

  final List<String> paths;
}

/// Files being dragged over the window, and the latest files that arrived.
final class IncomingFiles {
  const IncomingFiles({this.dragging = false, this.arrival});

  /// Whether files are being dragged over the window.
  final bool dragging;

  /// The latest files that arrived, for the Workspace to take.
  final FileArrival? arrival;
}

/// Carries files from wherever they enter the App (a drop anywhere in the
/// window, a file picker) to the Workspace that takes them.
class IncomingFilesCubit extends Cubit<IncomingFiles> {
  IncomingFilesCubit() : super(const IncomingFiles());

  void dragEntered() =>
      emit(IncomingFiles(dragging: true, arrival: state.arrival));

  void dragExited() => emit(IncomingFiles(arrival: state.arrival));

  /// Files arrived: dropped, or chosen in a file picker.
  void receive(List<String> paths) =>
      emit(IncomingFiles(arrival: FileArrival(paths)));
}

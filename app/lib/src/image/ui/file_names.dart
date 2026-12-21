/// The file name at the end of a Windows or POSIX [path].
String fileNameOf(String path) => path.split(RegExp(r'[\\/]')).last;

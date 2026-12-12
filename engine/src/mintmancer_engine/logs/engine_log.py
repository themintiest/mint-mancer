"""The Engine's log: a rotating file, stdout and stderr captured into it, no home folder.

The log lives in ``%LOCALAPPDATA%\\MintMancer\\logs``: ``engine.log``, rotated at
``MAX_BYTES`` into ``engine.log.1`` … ``engine.log.<BACKUP_COUNT>``. Every record is
also written to the Engine's original stderr.

Anything written to stdout or stderr afterwards, by Python, by a library while it is
imported, or by native code, is captured into the log line by line, and uncaught
exceptions, in any thread, are logged with their traceback. stdout belongs to JSON-RPC:
`engine_log` hands over a private copy of the original stdout for it, so nothing else can
write into the protocol.

The home folder is replaced with ``~`` in every line, in its long form and in its short
form (8.3 names), so the log can be shared as diagnostics without revealing the Windows
user name.
"""

import contextlib
import logging
import os
import re
import sys
import tempfile
import threading
from collections.abc import Iterator
from logging.handlers import RotatingFileHandler
from pathlib import Path
from types import TracebackType
from typing import BinaryIO, Literal, TextIO

LOG_FILE_NAME = "engine.log"
# engine.log and four rotated files of 5 MB each: at most 25 MB.
MAX_BYTES = 5 * 1024 * 1024
BACKUP_COUNT = 4

_FORMAT = "%(asctime)s %(levelname)s %(name)s [%(threadName)s] %(message)s"
_STDERR_LOGGER = "stderr"

logger = logging.getLogger(__name__)


def log_folder() -> Path:
    """``%LOCALAPPDATA%\\MintMancer\\logs``, or ``MintMancer\\logs`` in the temporary
    folder when %LOCALAPPDATA% is missing, empty or relative, as the App reads it."""
    local_app_data = os.environ.get("LOCALAPPDATA", "")
    base = local_app_data if os.path.isabs(local_app_data) else _temporary_folder()
    return Path(base) / "MintMancer" / "logs"


def _temporary_folder() -> str:
    """The temporary folder as Windows gives it (``GetTempPathW``: %TMP%, then %TEMP%, then
    the home folder), which is the one the App reads the log from. Python's own choice
    differs: it prefers %TEMP%, and falls back to the working directory."""
    if sys.platform == "win32":
        import ctypes

        get_temp_path = ctypes.windll.kernel32.GetTempPathW
        buffer = ctypes.create_unicode_buffer(32767)
        length = get_temp_path(len(buffer), buffer)
        if 0 < length < len(buffer):
            return buffer.value
    return tempfile.gettempdir()


class HomeFolderRedactingFormatter(logging.Formatter):
    """Formats records with the home folder replaced by ``~``, tracebacks included.

    The home folder is replaced in its long form and in its short form (8.3 names), both as
    Windows gives them, whichever form `home` is in. It asks Windows once, here.
    """

    def __init__(self, fmt: str, home: Path) -> None:
        super().__init__(fmt)
        # %USERPROFILE% can carry the \\?\ prefix and .. parts, which the paths in log
        # lines don't, and which Windows keeps in the forms it gives.
        given = _without_path_limit_prefix(str(home))
        if os.path.isabs(given):
            given = os.path.normpath(given)
        # %USERPROFILE% can name the home folder by its short form: start from the long one.
        long_form = _ask_windows("GetLongPathNameW", Path(given)) or given
        # Windows can give no short form of a long form it gave: then keep the spelling
        # `home` came in.
        short_form = _ask_windows("GetShortPathNameW", Path(long_form)) or given
        self._home = _home_pattern(long_form, short_form)

    def format(self, record: logging.LogRecord) -> str:
        text = super().format(record)
        return text if self._home is None else self._home.sub("~", text)


def _home_pattern(home: str, short_form: str | None) -> re.Pattern[str] | None:
    """Matches the home folder in any case, with either slash, or doubled backslashes.

    Each part of the folder matches its long or its short spelling, so a path that mixes
    them, such as ``D:\\Long Profiles\\JOHNDO~1``, matches too.
    """
    parts = _path_parts(home)
    # A home folder at a drive root, or none at all, would match too much.
    if len(parts) < 2:
        return None
    short_parts = _path_parts(short_form) if short_form else parts
    separator = r"[\\/]+"
    # A home folder on a share, \\server\share\..., starts with the slashes before it.
    start = r"[\\/]*" if re.match(r"[\\/]{2}", home) else ""
    if len(short_parts) == len(parts):
        body = separator.join(
            _either_spelling(long, short) for long, short in zip(parts, short_parts, strict=True)
        )
    else:
        # Windows shortens part by part, so this doesn't happen: match either form whole.
        forms = (separator.join(map(re.escape, form)) for form in (parts, short_parts))
        body = "(?:" + "|".join(forms) + ")"
    # Not followed by more of a name: C:\Users\ann must not match C:\Users\anna.
    return re.compile(start + body + r"(?![\w.-])", re.IGNORECASE)


def _path_parts(path: str) -> list[str]:
    return [part for part in re.split(r"[\\/]+", path) if part]


def _either_spelling(long: str, short: str) -> str:
    """A pattern for one part of a path, in its long or its short spelling."""
    if long == short:
        return re.escape(long)
    # The longer one first: where one starts the other, the shorter one alone would end the
    # match early.
    spellings = sorted((long, short), key=len, reverse=True)
    return "(?:" + "|".join(map(re.escape, spellings)) + ")"


def _ask_windows(
    function: Literal["GetLongPathNameW", "GetShortPathNameW"], folder: Path
) -> str | None:
    """`folder` in its long form or its short form (8.3 names), as Windows' `function` gives
    it, or None when Windows gives none or gives `folder` back unchanged.

    Windows gives none when the folder doesn't exist, when the call fails, or for the short
    form, when the folder's volume has 8.3 names turned off. Never raises.
    """
    if sys.platform != "win32":
        return None
    import ctypes

    ask = getattr(ctypes.windll.kernel32, function)

    def answer(path: str) -> str | None:
        try:
            size = ask(path, None, 0)
            if size == 0:
                return None
            buffer = ctypes.create_unicode_buffer(size)
            length = ask(path, buffer, size)
        except (OSError, ctypes.ArgumentError):
            return None
        # A length of `size` or more means the answer grew between the two calls.
        return buffer.value if 0 < length < size else None

    given = str(folder)
    found = answer(given)
    if found is None:
        # Past Windows' path limit of 260 characters, a path gets through only with the
        # \\?\ prefix, which takes a full path with backslashes, such as Windows gives.
        prefixed = answer(_with_path_limit_prefix(given))
        found = _without_path_limit_prefix(prefixed) if prefixed else None
    return None if found == given else found


def _with_path_limit_prefix(path: str) -> str:
    """`path` with the ``\\\\?\\`` prefix: ``C:\\Users`` is ``\\\\?\\C:\\Users``, and a path
    on a share, ``\\\\server\\share``, is ``\\\\?\\UNC\\server\\share``."""
    if path.startswith("\\\\"):
        return "\\\\?\\UNC\\" + path[2:]
    return "\\\\?\\" + path


def _without_path_limit_prefix(path: str) -> str:
    """`path` without the ``\\\\?\\`` prefix, with either slash: ``\\\\?\\C:\\Users`` is
    ``C:\\Users``, and ``\\\\?\\UNC\\server\\share`` is ``\\\\server\\share``. A path that
    names its volume another way keeps the prefix."""
    if share := re.match(r"[\\/]{2}\?[\\/]UNC[\\/]", path, re.IGNORECASE):
        return "\\\\" + path[share.end() :]
    return re.sub(r"^[\\/]{2}\?[\\/](?=[A-Za-z]:)", "", path)


class _OutputCapture:
    """Points file descriptors 1 and 2 at a pipe whose lines go to the log.

    `protocol` is a copy of the original stdout, for JSON-RPC only.
    """

    def __init__(self) -> None:
        read_fd, write_fd = os.pipe()
        self._reader = os.fdopen(read_fd, "rb")
        sys.stdout.flush()
        sys.stderr.flush()
        self.protocol: BinaryIO = os.fdopen(os.dup(1), "wb")
        os.dup2(write_fd, 1)
        os.dup2(write_fd, 2)
        os.close(write_fd)
        _point_windows_std_handles_at_fds()
        sys.stderr = open(  # lives as long as the process
            2, "w", encoding="utf-8", errors="backslashreplace", buffering=1, closefd=False
        )
        sys.stdout = sys.stderr
        self._thread = threading.Thread(target=self._pump, name="stderr", daemon=True)
        self._thread.start()

    def _pump(self) -> None:
        stderr_logger = logging.getLogger(_STDERR_LOGGER)
        for raw in self._reader:
            line = raw.decode("utf-8", errors="backslashreplace").rstrip("\r\n")
            if line:
                stderr_logger.warning("%s", line)

    def close(self) -> None:
        """Stop capturing, after logging what is already in the pipe."""
        sys.stderr.flush()
        devnull = os.open(os.devnull, os.O_WRONLY)
        os.dup2(devnull, 1)
        os.dup2(devnull, 2)  # closes the pipe's last write end
        os.close(devnull)
        self._thread.join(timeout=5)


def _point_windows_std_handles_at_fds() -> None:
    """Make native code that writes to the Windows standard output or error handle use
    fds 1 and 2 too."""
    if sys.platform != "win32":
        return
    import ctypes
    import msvcrt

    std_output_handle, std_error_handle = -11, -12
    ctypes.windll.kernel32.SetStdHandle(std_output_handle, msvcrt.get_osfhandle(1))
    ctypes.windll.kernel32.SetStdHandle(std_error_handle, msvcrt.get_osfhandle(2))


@contextlib.contextmanager
def engine_log(version: str) -> Iterator[BinaryIO]:
    """Log to the log file and stderr, and capture stdout and stderr, until the block ends.

    Yields the original stdout, the only way left to write to it: for JSON-RPC.

    If the log folder can't be written, the Engine still runs and logs to stderr only.
    """
    formatter = HomeFolderRedactingFormatter(_FORMAT, Path.home())
    handlers: list[logging.Handler] = []
    original_stderr = _original_stderr()
    if original_stderr is not None:
        console = logging.StreamHandler(original_stderr)
        console.setFormatter(formatter)
        handlers.append(console)

    folder = log_folder()
    file_error: OSError | None = None
    try:
        folder.mkdir(parents=True, exist_ok=True)
        file = RotatingFileHandler(
            folder / LOG_FILE_NAME, maxBytes=MAX_BYTES, backupCount=BACKUP_COUNT, encoding="utf-8"
        )
    except OSError as error:
        file_error = error
    else:
        file.setFormatter(formatter)
        handlers.append(file)

    # A failing handler must not write its own error to stderr: that would come
    # straight back into the log.
    logging.raiseExceptions = False
    logging.basicConfig(level=logging.INFO, handlers=handlers, force=True)
    if file_error is not None:
        logger.warning("The log folder can't be written: %s", file_error.strerror)

    capture = _OutputCapture()
    previous_thread_hook = threading.excepthook
    threading.excepthook = _log_uncaught_in_thread
    logger.info(
        "Engine %s started: Python %s, process %s",
        version,
        sys.version.split()[0],
        os.getpid(),
    )
    try:
        yield capture.protocol
    except BaseException as error:
        _log_uncaught(type(error), error, error.__traceback__)
        raise
    finally:
        logger.info("Engine stopped")
        capture.close()
        threading.excepthook = previous_thread_hook
        logging.shutdown()


def _original_stderr() -> TextIO | None:
    """A stream on a copy of the Engine's stderr from before the capture, if it has one."""
    try:
        fd = os.dup(2)
    except OSError:
        return None
    # Lives as long as the process.
    return open(fd, "w", encoding="utf-8", errors="backslashreplace", buffering=1)


def _log_uncaught(
    kind: type[BaseException], error: BaseException, traceback: TracebackType | None
) -> None:
    if issubclass(kind, KeyboardInterrupt | SystemExit):
        return
    logger.critical("Uncaught exception", exc_info=(kind, error, traceback))


def _log_uncaught_in_thread(args: threading.ExceptHookArgs) -> None:
    if args.exc_value is None or issubclass(args.exc_type, SystemExit):
        return
    thread = args.thread.name if args.thread is not None else "unknown"
    logger.critical(
        "Uncaught exception in thread %s",
        thread,
        exc_info=(args.exc_type, args.exc_value, args.exc_traceback),
    )

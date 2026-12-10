"""The Engine's log: a rotating file, stdout and stderr captured into it, no home folder.

The log lives in ``%LOCALAPPDATA%\\MintMancer\\logs``: ``engine.log``, rotated at
``MAX_BYTES`` into ``engine.log.1`` … ``engine.log.<BACKUP_COUNT>``. Every record is
also written to the Engine's original stderr.

Anything written to stdout or stderr afterwards, by Python, by a library while it is
imported, or by native code, is captured into the log line by line, and uncaught
exceptions, in any thread, are logged with their traceback. stdout belongs to JSON-RPC:
`engine_log` hands over a private copy of the original stdout for it, so nothing else can
write into the protocol.

The home folder is replaced with ``~`` in every line, so the log can be shared as
diagnostics without revealing the Windows user name.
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
from typing import BinaryIO, TextIO

LOG_FILE_NAME = "engine.log"
# engine.log and four rotated files of 5 MB each: at most 25 MB.
MAX_BYTES = 5 * 1024 * 1024
BACKUP_COUNT = 4

_FORMAT = "%(asctime)s %(levelname)s %(name)s [%(threadName)s] %(message)s"
_STDERR_LOGGER = "stderr"

logger = logging.getLogger(__name__)


def log_folder() -> Path:
    """``%LOCALAPPDATA%\\MintMancer\\logs``."""
    base = os.environ.get("LOCALAPPDATA") or tempfile.gettempdir()
    return Path(base) / "MintMancer" / "logs"


class HomeFolderRedactingFormatter(logging.Formatter):
    """Formats records with the home folder replaced by ``~``, tracebacks included."""

    def __init__(self, fmt: str, home: Path) -> None:
        super().__init__(fmt)
        self._home = _home_pattern(home)

    def format(self, record: logging.LogRecord) -> str:
        text = super().format(record)
        return text if self._home is None else self._home.sub("~", text)


def _home_pattern(home: Path) -> re.Pattern[str] | None:
    """Matches the home folder in any case, with either slash, or doubled backslashes."""
    parts = [part for part in re.split(r"[\\/]+", str(home)) if part]
    # A home folder at a drive root, or none at all, would match too much.
    if len(parts) < 2:
        return None
    separator = r"[\\/]+"
    body = separator.join(re.escape(part) for part in parts)
    # Not followed by more of a name: C:\Users\ann must not match C:\Users\anna.
    return re.compile(body + r"(?![\w.-])", re.IGNORECASE)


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

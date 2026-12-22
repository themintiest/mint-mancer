"""The Engine process's commit charge, as Windows counts it: the memory that the process has
committed and that the page file has to back, which is what runs out on a machine with
little RAM.

The process is the one the Engine names in its log when it starts. A virtual
environment's `python.exe` is a launcher that starts the real interpreter as its child, so
the process the tests started may not be the Engine.
"""

import ctypes
import re
from ctypes import wintypes
from dataclasses import dataclass

from conftest import EngineProcess

_PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
_PROCESS_VM_READ = 0x0010
_STARTED = re.compile(r"Engine \S+ started: Python \S+, process (\d+)")


class _ProcessMemoryCounters(ctypes.Structure):
    _fields_ = [
        ("cb", wintypes.DWORD),
        ("PageFaultCount", wintypes.DWORD),
        ("PeakWorkingSetSize", ctypes.c_size_t),
        ("WorkingSetSize", ctypes.c_size_t),
        ("QuotaPeakPagedPoolUsage", ctypes.c_size_t),
        ("QuotaPagedPoolUsage", ctypes.c_size_t),
        ("QuotaPeakNonPagedPoolUsage", ctypes.c_size_t),
        ("QuotaNonPagedPoolUsage", ctypes.c_size_t),
        ("PagefileUsage", ctypes.c_size_t),
        ("PeakPagefileUsage", ctypes.c_size_t),
    ]


@dataclass(frozen=True)
class Commit:
    """A process's commit charge now, and the most it has reached since it started, in
    bytes."""

    now: int
    peak: int


def engine_commit(engine: EngineProcess) -> Commit:
    """The commit charge of the Engine process that `engine`'s log names."""
    return _commit(engine_pid(engine))


def engine_pid(engine: EngineProcess) -> int:
    """The id of the Engine process that `engine`'s log names."""
    pids = _STARTED.findall(engine.log())
    assert pids, "The Engine's log doesn't name its process"
    return int(pids[-1])


def _commit(pid: int) -> Commit:
    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    psapi = ctypes.WinDLL("psapi", use_last_error=True)
    kernel32.OpenProcess.restype = wintypes.HANDLE
    handle = kernel32.OpenProcess(_PROCESS_QUERY_LIMITED_INFORMATION | _PROCESS_VM_READ, False, pid)
    if not handle:
        raise ctypes.WinError(ctypes.get_last_error())
    try:
        counters = _ProcessMemoryCounters()
        counters.cb = ctypes.sizeof(counters)
        if not psapi.GetProcessMemoryInfo(
            wintypes.HANDLE(handle), ctypes.byref(counters), counters.cb
        ):
            raise ctypes.WinError(ctypes.get_last_error())
        return Commit(now=counters.PagefileUsage, peak=counters.PeakPagefileUsage)
    finally:
        kernel32.CloseHandle(wintypes.HANDLE(handle))

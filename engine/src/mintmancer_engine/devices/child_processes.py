"""Every process the Engine starts ends with the Engine, however the Engine ends: by exiting,
crashing or being killed.

The Engine puts itself into a Windows job object of its own with kill-on-close, before it
starts any child process, and holds the only handle to it. A child process joins its parent's
job, and this one doesn't let any break away. When the Engine's process ends, Windows closes
the handle, and with it ends every process left in the job.

A process stuck inside a driver call may end only when the call returns.
"""

import ctypes
import logging
import sys
from ctypes import wintypes

logger = logging.getLogger(__name__)

_JOB_OBJECT_EXTENDED_LIMIT_INFORMATION = 9
_JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE = 0x00002000


class _BasicLimitInformation(ctypes.Structure):
    _fields_ = [
        ("PerProcessUserTimeLimit", wintypes.LARGE_INTEGER),
        ("PerJobUserTimeLimit", wintypes.LARGE_INTEGER),
        ("LimitFlags", wintypes.DWORD),
        ("MinimumWorkingSetSize", ctypes.c_size_t),
        ("MaximumWorkingSetSize", ctypes.c_size_t),
        ("ActiveProcessLimit", wintypes.DWORD),
        ("Affinity", ctypes.c_size_t),
        ("PriorityClass", wintypes.DWORD),
        ("SchedulingClass", wintypes.DWORD),
    ]


class _ExtendedLimitInformation(ctypes.Structure):
    _fields_ = [
        ("BasicLimitInformation", _BasicLimitInformation),
        ("IoInfo", ctypes.c_ulonglong * 6),  # IO_COUNTERS
        ("ProcessMemoryLimit", ctypes.c_size_t),
        ("JobMemoryLimit", ctypes.c_size_t),
        ("PeakProcessMemoryUsed", ctypes.c_size_t),
        ("PeakJobMemoryUsed", ctypes.c_size_t),
    ]


def end_child_processes_with_engine() -> None:
    """Make every process this one starts from now on end when this one does.

    When Windows refuses, the Engine carries on without that, and the log says so.
    """
    if sys.platform != "win32":
        return
    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel32.GetCurrentProcess.restype = wintypes.HANDLE
    kernel32.CreateJobObjectW.restype = wintypes.HANDLE
    kernel32.CreateJobObjectW.argtypes = [wintypes.LPVOID, wintypes.LPCWSTR]
    kernel32.SetInformationJobObject.argtypes = [
        wintypes.HANDLE,
        ctypes.c_int,
        wintypes.LPVOID,
        wintypes.DWORD,
    ]
    kernel32.AssignProcessToJobObject.argtypes = [wintypes.HANDLE, wintypes.HANDLE]
    kernel32.CloseHandle.argtypes = [wintypes.HANDLE]

    # No security attributes: no child process inherits the handle.
    job = kernel32.CreateJobObjectW(None, None)
    if not job:
        _log_failure("CreateJobObjectW")
        return
    limits = _ExtendedLimitInformation()
    # Without JOB_OBJECT_LIMIT_BREAKAWAY_OK and its silent form, no child can leave the job.
    limits.BasicLimitInformation.LimitFlags = _JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
    if not kernel32.SetInformationJobObject(
        job, _JOB_OBJECT_EXTENDED_LIMIT_INFORMATION, ctypes.byref(limits), ctypes.sizeof(limits)
    ):
        _log_failure("SetInformationJobObject")
    elif not kernel32.AssignProcessToJobObject(job, kernel32.GetCurrentProcess()):
        _log_failure("AssignProcessToJobObject")
    else:
        # The handle stays open until the process ends: closing it would end the Engine.
        logger.info("Child processes: they end with the Engine")
        return
    kernel32.CloseHandle(job)


def _log_failure(function: str) -> None:
    logger.warning(
        "Child processes may outlive the Engine: %s failed: %s",
        function,
        ctypes.WinError(ctypes.get_last_error()),
    )

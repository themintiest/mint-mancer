"""The Engine's child processes end with the Engine, however it ends.

The children here hang in user mode. A process stuck inside a driver call may end only when
the call returns, whatever ends it, so no test covers that.
"""

import ctypes
import os
import signal
import time
from collections.abc import Callable
from contextlib import closing
from ctypes import wintypes
from pathlib import Path

import pytest
from conftest import EngineProcess, assert_valid
from job_requests import HELLO, job_run, write_image
from process_memory import engine_pid

type StartEngine = Callable[..., EngineProcess]

CHILDREN_END = "Child processes: they end with the Engine"
_SYNCHRONIZE = 0x00100000
_PROCESS_TERMINATE = 0x0001
_WAIT_OBJECT_0 = 0

_kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
_kernel32.OpenProcess.restype = wintypes.HANDLE
_kernel32.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
_kernel32.WaitForSingleObject.restype = wintypes.DWORD
_kernel32.WaitForSingleObject.argtypes = [wintypes.HANDLE, wintypes.DWORD]
_kernel32.TerminateProcess.argtypes = [wintypes.HANDLE, wintypes.UINT]
_kernel32.CloseHandle.argtypes = [wintypes.HANDLE]


class RunningProcess:
    """A running process, held by a handle, so that its id can't come to mean another one."""

    def __init__(self, pid: int) -> None:
        self._handle = _kernel32.OpenProcess(_SYNCHRONIZE | _PROCESS_TERMINATE, False, pid)
        if not self._handle:
            raise ctypes.WinError(ctypes.get_last_error())

    def ends_within(self, seconds: float) -> bool:
        waited = _kernel32.WaitForSingleObject(self._handle, int(seconds * 1000))
        return waited == _WAIT_OBJECT_0

    def close(self) -> None:
        """End the process, if a failed test left it running, and let go of it."""
        _kernel32.TerminateProcess(self._handle, 1)
        _kernel32.CloseHandle(self._handle)


def child_process(pid_file: Path) -> RunningProcess:
    """The child process that names itself in `pid_file`, once it runs."""
    deadline = time.monotonic() + 30
    while not pid_file.exists():
        assert time.monotonic() < deadline, "The Engine's child process didn't start"
        time.sleep(0.05)
    child = RunningProcess(int(pid_file.read_text(encoding="utf-8")))
    assert not child.ends_within(0)
    return child


def test_killing_the_engine_during_startup_ends_its_vulkan_probe(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    pid_file = tmp_path / "probe.pid"
    engine = start_engine_with_fake(vulkan_probe="hang", child_pid_file=pid_file)

    with closing(child_process(pid_file)) as probe:
        # The Engine's own process, which a virtual environment's python.exe only launches.
        os.kill(engine_pid(engine), signal.SIGTERM)  # TerminateProcess

        # Well within the probe's own timeout of 10 s.
        assert probe.ends_within(5)


@pytest.mark.parametrize("ending", ["exit", "crash"])
def test_a_child_process_ends_when_the_engine_exits_or_crashes(
    start_engine_with_fake: StartEngine, tmp_path: Path, ending: str
):
    pid_file = tmp_path / "child.pid"
    settings = {"crash": 1} if ending == "crash" else {}
    engine = start_engine_with_fake(
        runtime_starts_child=1, child_pid_file=pid_file, vulkan_probe="crash", **settings
    )
    assert_valid(engine.request(HELLO), "EngineHelloResponse")

    with closing(child_process(pid_file)) as child:
        if ending == "crash":
            write_image(tmp_path / "input.png", 8, 8)
            engine.send(job_run(tmp_path))
            assert engine.process.wait(timeout=30) != 0
            assert "Engine stopped" not in engine.log()
        else:
            exit_code, _ = engine.close()
            assert exit_code == 0

        assert child.ends_within(5)


def test_the_engine_starts_no_child_process_before_it_makes_them_end_with_it(
    start_engine_with_fake: StartEngine,
):
    engine = start_engine_with_fake(vulkan_probe="crash")
    assert_valid(engine.request(HELLO), "EngineHelloResponse")
    engine.close()

    log = engine.log()
    # The fake logs every child process that the Engine starts.
    first_child = log.index("Child process: ")
    assert "vulkan_probe.py" in log[first_child:].splitlines()[0]
    assert 0 <= log.find(CHILDREN_END) < first_child

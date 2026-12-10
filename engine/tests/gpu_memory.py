"""A GPU's memory, as tests see and take it: the first usable CUDA Device, nvidia-smi's
reading of the memory in use, and a separate process that holds memory, as another program
on the machine would.
"""

import importlib.util
import os
import subprocess
import sys
from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path

import pytest
from conftest import EngineProcess
from job_requests import HELLO

NVIDIA_SMI = Path(os.environ.get("SystemRoot", r"C:\Windows")) / "System32" / "nvidia-smi.exe"

# Holds all but argv[1] bytes of the GPU's free memory, written to so that it is really in
# use, until its stdin closes.
_HOLD_MEMORY = """
import sys, torch
leave = int(sys.argv[1])
free, _ = torch.cuda.mem_get_info()
held = torch.ones(max(free - leave, 0), dtype=torch.uint8, device="cuda")
torch.cuda.synchronize()
print("holding", flush=True)
sys.stdin.read()
"""


def require_torch() -> None:
    if importlib.util.find_spec("torch") is None:
        pytest.skip("PyTorch isn't installed: uv sync --group torch-cuda")


def cuda_device(engine: EngineProcess) -> str:
    """The id of the Engine's first usable CUDA Device, or skip."""
    devices = engine.request(HELLO)["result"]["devices"]
    usable = [d["id"] for d in devices if d["kind"] == "cuda" and d["status"] == "usable"]
    if not usable:
        pytest.skip("No usable CUDA Device")
    return usable[0]


def memory_used(device: str) -> int:
    """The bytes of GPU memory in use on `device` (`cuda:<index>`), by every process."""
    result = subprocess.run(
        [str(NVIDIA_SMI), "--query-gpu=index,memory.used", "--format=csv,noheader,nounits"],
        capture_output=True,
        text=True,
        check=True,
    )
    used = dict(line.split(", ") for line in result.stdout.splitlines() if line.strip())
    return int(used[device.removeprefix("cuda:")]) * 1024 * 1024


@contextmanager
def memory_held_elsewhere(leave_free: int) -> Iterator[None]:
    """Another process holds all of the GPU's free memory but `leave_free` bytes."""
    holder = subprocess.Popen(
        [sys.executable, "-c", _HOLD_MEMORY, str(leave_free)],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
    )
    try:
        assert holder.stdout is not None
        assert holder.stdout.readline().strip() == b"holding"
        yield
    finally:
        holder.communicate(timeout=60)

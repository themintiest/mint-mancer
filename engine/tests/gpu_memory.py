"""A GPU's memory, as tests see and take it: the first usable NVIDIA GPU, nvidia-smi's
readings of its memory, and a separate process that holds memory, as another program
on the machine would.
"""

import importlib.util
import os
import subprocess
import sys
import threading
from collections.abc import Iterator
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path

import pytest
from conftest import EngineProcess
from job_requests import HELLO

# The context `tiled()` adds on each side of a tile, in input pixels.
TILE_OVERLAP = 32
NVIDIA_SMI = Path(os.environ.get("SystemRoot", r"C:\Windows")) / "System32" / "nvidia-smi.exe"

# Holds argv[1] bytes of the GPU's memory, written to so that it is really in use, until its
# stdin closes.
_HOLD_MEMORY = """
import sys, torch
held = torch.ones(int(sys.argv[1]), dtype=torch.uint8, device="cuda")
torch.cuda.synchronize()
print("holding", flush=True)
sys.stdin.read()
"""


def require_torch() -> None:
    if importlib.util.find_spec("torch") is None:
        pytest.skip("PyTorch isn't installed: uv sync --group torch-cuda")


NVIDIA = 0x10DE


def cuda_device(engine: EngineProcess) -> str:
    """The id of the Engine's first usable NVIDIA GPU, or skip."""
    devices = engine.request(HELLO)["result"]["devices"]
    usable = [
        d["id"]
        for d in devices
        if d["kind"] == "gpu" and d.get("vendor_id") == NVIDIA and d["status"] == "usable"
    ]
    if not usable:
        pytest.skip("No usable NVIDIA GPU")
    return usable[0]


def memory_used(device: str) -> int:
    """The bytes of GPU memory in use on `device` (its UUID), by every process."""
    return _memory(device, "used")


def memory_free(device: str) -> int:
    """The bytes of GPU memory free on `device`, as the Engine's Device detection reads it."""
    return _memory(device, "free")


def memory_total(device: str) -> int:
    """The bytes of GPU memory on `device`."""
    return _memory(device, "total")


def _memory(device: str, reading: str) -> int:
    result = subprocess.run(
        [str(NVIDIA_SMI), f"--query-gpu=uuid,memory.{reading}", "--format=csv,noheader,nounits"],
        capture_output=True,
        text=True,
        check=True,
    )
    mib = {
        uuid.strip().lower().removeprefix("gpu-"): value
        for uuid, value in (line.split(", ") for line in result.stdout.splitlines() if line.strip())
    }
    return int(mib[device]) * 1024 * 1024


@contextmanager
def memory_held_elsewhere(device: str, leave_free: int) -> Iterator[None]:
    """Another process holds all of the free memory of `device` but `leave_free` bytes, and a
    few hundred MiB less for its own CUDA context. Free as nvidia-smi counts it: CUDA's own
    figure leaves out what other programs use."""
    hold = max(memory_free(device) - leave_free, 0)
    holder = subprocess.Popen(
        [sys.executable, "-c", _HOLD_MEMORY, str(hold)],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
    )
    try:
        assert holder.stdout is not None
        assert holder.stdout.readline().strip() == b"holding"
        yield
    finally:
        holder.communicate(timeout=60)


def nvidia_smi_uuids() -> set[str]:
    """The UUIDs of the NVIDIA GPUs, as nvidia-smi gives them, without its `GPU-` prefix."""
    result = subprocess.run(
        [str(NVIDIA_SMI), "--query-gpu=uuid", "--format=csv,noheader"],
        capture_output=True,
        text=True,
        check=True,
    )
    return {line.strip().removeprefix("GPU-") for line in result.stdout.splitlines() if line}


def largest_tile_pixels(image_side: int, side: int) -> int:
    """The input pixels of the largest tile when a square image is cut into tiles of `side`
    px from its top-left corner, each with up to TILE_OVERLAP px of context on every side
    that the image extends to. A corner tile has context on two sides only, and a tile
    inside the image on all four."""
    widths = [
        min(x + side + TILE_OVERLAP, image_side) - max(x - TILE_OVERLAP, 0)
        for x in range(0, image_side, side)
    ]
    return max(widths) ** 2


@dataclass
class Peak:
    value: int = 0


@contextmanager
def peak_memory_used(gpu: str) -> Iterator[Peak]:
    """The most GPU memory in use on `gpu`, by every process, read by nvidia-smi as often as
    it answers, while the block runs."""
    peak = Peak()
    done = threading.Event()

    def sample() -> None:
        while not done.is_set():
            peak.value = max(peak.value, memory_used(gpu))

    sampler = threading.Thread(target=sample)
    sampler.start()
    try:
        yield peak
    finally:
        done.set()
        sampler.join()
